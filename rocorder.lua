--!nocheck
-- ROCORDER — replay recorder for Xeno (and other executors with file IO).
--
-- Tk-style in-game UI: record/instant-replay/settings/files/sources tabs.
-- Single-source-of-truth settings live on disk in ROCORDER/settings.json so
-- they survive reloads.
--
-- File format identifiers — ROCORDER/4 (BREAKING, 2.0.0-alpha):
--   .rec       ROCORDER/4      — line 1 JSON header, then one tagged line each:
--       F<t>[*<k>][!];<ent>;<ent>;...[;cam:px,py,pz,qx,qy,qz,qw,fov]
--         <t>    seconds since Start, on the SAMPLE clock (see G15 below)
--         *<k>   this sample stands for k consecutive tick slots (k>1 only)
--         !      KEYFRAME FLAG. Every entity on this line is written in FULL —
--                presence bitmap only, no `unchanged` elision — so a decoder
--                may BEGIN here with no carry-forward state. Written every
--                KEYFRAME_SEC seconds (default 5), on the first frame of a
--                file, on any revision roll, whenever ELIDE_UNCHANGED is off,
--                and on EVERY frame of an Instant-Replay clip. The flag binds
--                to the TIME TOKEN, after `*<k>` if that is present:
--                `F12.3456!`, `F12.3456*3!`.  A decoder that does not care
--                about random access may strip a trailing `!` and is then
--                reading exactly what it read before this token existed.
--                DOCUMENTED IN 2.4.0. The recorder has written it since
--                2.0.0-alpha and NO GRAMMAR EVER MENTIONED IT — MEASURED on
--                the first live recording, 1,628 frames: 1,612 plain,
--                11 `F…!`, 5 `F…*k` (1612+11+5 = 1628, re-derived by
--                tools/verify_rec_grammar.py). An independent decoder written
--                strictly from the block you are reading died on the FIRST
--                FRAME LINE, `F0.0122!`, which in that file is LINE 17 —
--                lines 2-16 are the opening `#E`/`#P`/`#J` records.
--                !! CORRECTED 2026-08-17: this block said "LINE 2" until a
--                Python parser driven by this very block was pointed at the
--                artifact and reported 17. The token was right and the line
--                number was decoration — inside the paragraph documenting a
--                documentation defect.
--                It is deliberately NOT in `requiredFeatures`: a reader that
--                ignores it decodes every frame correctly (it merely loses the
--                seek hint), which is this file's own test for constitutive vs
--                additive, and putting it there would make every 2.0–2.3 file
--                retroactively under-declared.
--         <ent>  <uid>~<rev>~<presence>~<unchanged>:<pose>|<pose>|...
--                [^<jpresence>~<junchanged>:<jpose>|<jpose>|...]
--                  the `^` JOINT SECTION exists ONLY in ROCORDER/5 files —
--                  those that declare "joints/1" in requiredFeatures. See the
--                  2.5.0-alpha block below. "^" is in neither base64url nor
--                  the separator set (";", ":", "|", "~", "*", ",", "!").
--                  rev        revision (life) counter for this uid, 0-based
--                  presence   base64url bitmap over the revision's slot table;
--                             EMPTY means "every declared slot is present"
--                  unchanged  base64url bitmap, same slot space; a set bit
--                             means "same pose as my previous emitted frame,
--                             pose omitted"; EMPTY means "nothing elided"
--                  poses      slot order, for slots present AND not unchanged
--                  each pose = px,py,pz,qx,qy,qz,qw
--       #E <json>  entity/revision opened   {u,r,t,k,rt,n,d,src}
--       #P <json>  part-slot declarations   {u,r,t,f,p:[partInfo,...]}
--       #J <json>  joint graph for (u,r)    {u,r,t,j:[{n,p0s,p1s,p0,p1,c0,c1}]}
--       #C <json>  revision closed          {u,r,t}
--       #H <json>  health counters, every HEALTH_INTERVAL seconds
--       #M <json>  end-of-recording record  (mirrors .meta.json)
--     ANNOTATION records (2.3.0) — additive, listed in header.annotations,
--     NEVER in header.requiredFeatures, because a reader that skips them
--     decodes exactly what it decoded before they existed:
--       #R <json>  presence transition      {u,r,t,i,d,w}
--                    i  true = entered capture scope, false = left it
--                    d  distance in studs from the capture origin at the
--                       transition (nil when the reason is not distance)
--                    w  why: "radius" | "budget" | "filter" | "gone" | "seed"
--       #O <json>  seat occupancy change    {u,r,t,p,s,i}
--                    u  the VEHICLE's uid,  p  the occupant's uid (a UserId,
--                    or nil for a non-player Humanoid), s the seat's slot,
--                    i  true = sat down, false = got up
--     A later #P for the same (u,r,s) SUPERSEDES the earlier one.
--     Every line is append-only and the stream is PREFIX-VALID: truncate it
--     anywhere (crash, alt-F4) and it is still a shorter valid recording that
--     rec_recover.py can turn back into .rig.json + .meta.json.
--
--   TWO CLASSES OF IN-BAND RECORD, and the distinction is load-bearing:
--     CONSTITUTIVE  #E #P #J #C — a frame CANNOT be decoded without them.
--                   Adding one of these is a FORMAT BUMP.
--     ANNOTATION    #H #M #R #O — diagnostic. A reader that drops them still
--                   decodes every frame correctly; it simply knows less about
--                   WHY an entity is absent. Adding one of these is additive,
--                   is declared in header.annotations, and is NOT a bump.
--     `#R` is the honest carrier for the radius rule: an entity that leaves
--     the capture radius stops emitting columns, and WITHOUT `#R` a reader has
--     to INFER the gap by diffing which uids appear per frame. Inference is
--     what this project keeps getting wrong, so the gap is now stated.
--   .rig.json  ROCORDER-RIG/4  — per-life revisions; joints carry part0Slot /
--                                 part1Slot (Instance.Name is display only)
--   .meta.json ROCORDER-META/2 — written at START (complete=false) and
--                                 rewritten at STOP (complete=true)
--   .debug.log diagnostic events (toggle via Settings > Capture > Debug)
--
-- WHY /4 IS A BREAKING BUMP (all MEASURED on the 863.8 MB Rivals session):
--   * ROCORDER/3 columns were POSITIONAL with no per-column identity; 61 of 67
--     uids changed their column count mid-stream with no in-band marker.
--     /4 keys every column on (uid, rev, slot) and declares the mapping in the
--     stream itself.  Bitmap cost: +0.364 B/part/frame (+0.60%).  An explicit
--     id column would have cost +2.618 B/part/frame (+4.34%) — 7.19x more.
--   * 36.028% of /3 frames were byte-identical padding written by the catchup
--     loop.  /4 writes one frame per real sample and carries *<k>.
--   * frame t was slot time while every lifetime was real time (G15).  /4 puts
--     both on the sample clock and logs the skew it used to hide.
-- A /3 reader MUST refuse a /4 file: the `format` string changed AND frame
-- lines now start with `F` instead of `t=`, so a /3 scanner finds zero frames.
--
-- ===========================================================================
-- 2.5.0-alpha — ROCORDER/5: PER-JOINT POSE CAPTURE.  [2.5.0/JOINTS]
--
-- WHAT IT IS. With `CAPTURE_JOINTS` on, every entity token carries a second
-- section after a `^`, built on the JOINT index space with the same four
-- mechanics as the part section:
--
--     <uid>~<rev>~<presence>~<unchanged>:<poses>^<jpresence>~<junchanged>:<jposes>
--
-- A joint's identity is its INDEX in that (uid, rev)'s `#J` `j` array. A joint
-- pose is `Motor6D.Transform`, encoded by the same `%.<pos>f`/`%.<rot>f`
-- encoder as a part pose.
--
-- WHY IT IS A BUMP AND NOT AN ANNOTATION. A frame's joint poses are
-- CONSTITUTIVE the moment anything consumes them, so a /4 reader must refuse a
-- file that has them. Two independent refusals: `format` becomes
-- "ROCORDER/5", and `requiredFeatures` gains "joints/1". With the flag OFF the
-- frame grammar and every CONSTITUTIVE record are byte-for-byte unchanged and
-- the file still says ROCORDER/4 — the version describes the FILE, not the
-- writer, which is the only scheme under which turning the flag off does not
-- strand every tool in the tree.
--
-- THAT SENTENCE USED TO SAY "the FILE is byte-for-byte the /4 it always was",
-- IN THREE PLACES, AND IT WAS FALSE IN THREE DIFFERENT WAYS. THE THIRD IS
-- STILL TRUE OF THIS FILE AND IS WRITTEN OUT AFTER THE OTHER TWO.
--   * `capturePolicy.jointPosesNote` changed text, so the HEADER differs
--     (MEASURED, adversarial_r16j/verify_v4_identical.py: keys added none,
--     removed none, changed exactly {capturePolicy}). The header is not a
--     constitutive record and no /4 reader keys on that note, so the file is
--     still a /4 — but it is not the same bytes, and the correct claim is the
--     one now written above, which this file had already got right at 2.3.0.
--   * FOR ONE ROUND IT WAS FALSE OF A CONSTITUTIVE RECORD TOO. [2.5.0/JLAZY]
--     gated the Instant-Replay `#J` on `e.jn`, which is nil on every /4 row,
--     so a /4 clip carried NO BIND GRAPH AT ALL while 2.4.4-alpha and 8814338
--     both carried one. Fixed at Replay:save; the gate that measures it is
--     evidence/replay/recorder_v2/joints_r16h/verify_ir_declare.py, which
--     drives the real declaration region of all three builds in a Lua VM.
--     A claim of byte-identity that no instrument checks is a claim that
--     drifts, and this one did.
--   * THE THIRD IS OPEN, AND THE SENTENCE ABOVE IS STILL WRONG BECAUSE OF IT.
--     `#J` IS A CONSTITUTIVE RECORD (without it rocorder_importer.py guesses a
--     hierarchy from part names: MEASURED 0 of 119 and 0 of 131 viewmodel
--     links synthesizable on the one real /4 recording with a viewmodel), AND
--     WITH CAPTURE_JOINTS OFF IT IS NOT THE SAME RECORD 2.4.4-alpha WRITES.
--     `Tracker:_appendNewParts` calls `Tracker:_mergeJoints` UNCONDITIONALLY
--     -- it is not behind CAPTURE_JOINTS -- so a joint whose Motor6D is
--     destroyed (a tool swap, an accessory churn) keeps its index forever and
--     `#J` is re-emitted whole.  MEASURED by driving the real
--     `_appendNewParts` of each build in its own Lua VM (evidence/replay/
--     recorder_v2/adversarial_r17_drift/verify_drift_scenarios.py -- 3 of 7
--     scenarios differ): ONE tool swap -> 2.4.4 declares 3 joints, this build
--     declares 4, the extra one naming a destroyed part's slot; a 100-swap
--     ladder -> 2 joints / 28,484 B against 101 joints / 754,318 B, a 26.48x
--     payload, quadratic because `#J` is re-emitted whole each time.  On the
--     real 11.8 MB recording, replaying its own observed collectJoints
--     sequence under both rules (measure_real_J_merge.py): 110 joints /
--     99,331 B wholesale against 147-203 joints / 118,161-150,307 B merged,
--     i.e. 1.19x-1.51x.
--     IT CUTS BOTH WAYS AND BOTH HALVES ARE REAL.  The merge also FIXES
--     [2.4.3/JOINTRETRY] -- two lives in that file ship a body with NO
--     SKELETON under the wholesale rule and 15 joints under the merge -- and
--     it inflates the viewmodel, whose graph churns 6 times inside one
--     revision.  `_mergeJoints` IS NOT A REGRESSION.  IT IS A DIFFERENT /4
--     FILE.  What is wrong is the claim that it is the same one.
--     THE FRAME STREAM IS GENUINELY UNCHANGED: a radius leave-and-return with
--     a revision roll while away, a viewmodel new life, and a late -1 endpoint
--     resolve are BYTE FOR BYTE identical between the two builds, elided and
--     unelided, counters and span log included.  The whole divergence is `#J`.
--     THE REPAIR IS NOT "WIDEN THE CLAIM".  A /4 `#J` is a sidecar no frame
--     column indexes into, so a dead joint costs 1.19x-1.51x for nothing,
--     while /5 needs the index kept for identity.  Do NOT simply make `#J`
--     lazy -- that is what [2.5.0/JLAZY] did and it dropped `#J` from /4
--     Instant-Replay clips entirely.  `v4codec.py:409` already honours `f` on
--     `#J`, so the READER is ready for an append-shaped declaration and the
--     WRITER is not.
--
-- THE PRICE, MEASURED — on the repaired first live /4 recording
-- (11,838,053 B, 1,628 frames, 93.9% of its pose bytes belonging to rigs,
-- i.e. the WORST case for this feature):
--   * a part column costs a mean 59.383 B over 184,198 emitted columns
--   * a joint column costs a mean 51.899-52.310 B — 0.874x, because joint
--     transforms are LOCAL offsets while part poses are WORLD positions at
--     ~7,000 studs and the encoder is TEXT, so digit count is byte count
--   * 109,850 joint-frames where both endpoint slots are present
--   * -> +49.09% of the file with no elision, +33.30-33.84% at the rig
--        elision rate that file actually shows (32.154%)
-- THIS PARAGRAPH HAS BEEN WRONG TWICE.  BOTH WRONG VERSIONS ARE NAMED HERE SO
-- THAT NOBODY RESTORES ONE.  CAPTURE_LAYER.md section 6 had "+58% to +79% on
-- rig columns", INFERRED from `joints / parts`, pricing a joint column at a
-- part column.  Then price_joints.py 1.1.1 had "60.344 B / 50.219 B / 0.832x
-- / +47.5% / +32.2%", which counted the `|` separators into the part column
-- under a docstring saying it did not, and priced the JOINT column from
-- `#J`'s STATIC BIND OFFSETS rather than from the 109,850 real transforms
-- sitting in the same directory.  The figures above are TWO INDEPENDENT
-- re-derivations that agree: adversarial_r15j/reprice_richest.json (51.899 B,
-- +33.30%) and adversarial_r17j/rederive_joint_price.py ->
-- R17J_JOINT_PRICE.json (52.310 B, +33.84%); 109,850 / 111,914 / 59.383 B /
-- 32.154% reproduce EXACTLY between them.  The 0.54-point spread is the
-- joint-column model, and the decision does not turn on 0.54 points.
-- THE PRICE IS STRUCTURALLY BLIND TO A DEAD JOINT (MEASURED,
-- adversarial_r17_drift/measure_churn_frame_cost.py): 100 permanently-absent
-- joints on a 15-live-joint rig over 9,000 frames cost +359,976 B (+2.487%)
-- of frame bytes while the joint pose COLUMN COUNT -- the quantity the pricer
-- counts -- stays flat at 134,940.  The price assumes a STATIC joint graph;
-- the real file's viewmodel graph churns 6 times inside one revision, and see
-- the third byte-identity correction above for why that graph now grows.
--
-- WHAT IT UNBLOCKS. `Motor6D.Transform` is MEASURED at 0.110 µs against `C0`'s
-- 1.222 µs — an 11.09x win (VERIFICATION.md 1.5) — and it is dead code today
-- for exactly one reason: the motion stream carries no joint data, so the
-- editor has nothing to write into it. With joints in the stream that playback
-- path becomes live, and D-2's final version (full keyframe animation on
-- everything) has the angles it needs instead of only world-space part
-- CFrames.
--
-- WHAT IS NOT PROVEN, and it is the one that can make this feature silently
-- worthless: whether `Motor6D.Transform` READS BACK as the animated pose on a
-- live client. It is written by the Animator; nothing here has ever run in a
-- client. If it reads identity, this writes 15 columns of nothing per rig per
-- frame and every other counter in the file looks healthy. That is why the
-- `#H` record carries `joints.cols` AND `joints.moved` — on the first live /5
-- recording, `cols > 0 and moved == 0` is the feature being broken, said by
-- the artifact, with no inference required.
--
-- A NOTE ON THE FREE ALTERNATIVE, because it was measured and rejected rather
-- than missed. `Part1.CFrame = Part0.CFrame . C0 . Transform . C1^-1`, and
-- `#J` already carries C0 and C1 while the two endpoint parts are already
-- ordinary columns — so the joint transform is DERIVABLE from any existing /4
-- file at zero added bytes. MEASURED (recorder_v2/derive_joints.py 1.0.1) on
-- the first live recording: 109,850 samples, rigidity residual 5.321e-08, and
-- on limb joints 69.27% of derived translations under 1e-3 studs and 92.04%
-- under 1e-2 — a wrong C0/C1 convention would put EVERY sample at the limb
-- offset, so the algebra is confirmed. But 1.97% of limb samples exceed one
-- stud, concentrated in six contiguous time runs on one revision (max 136.905
-- studs), and the viewmodel is 67% above 1e-2: wherever a game WRITES C0 at
-- runtime the `#J` bind offsets are stale and the derivation is confidently,
-- rigidly wrong. Derivation is kept as a cross-check and as the only route for
-- the /4 files that already exist. It is not the capture design.
-- ===========================================================================
--
-- ===========================================================================
-- 2.2.0-alpha — REVISION IDENTITY FIX (D-A / D-B / D2). READ THIS BEFORE
-- TOUCHING THE VIEWMODEL LIFECYCLE.
--
-- The FIRST EVER live ROCORDER/4 recording, 2026-08-16, was 95% undecodable:
-- 61 of 1628 frames. One root cause, two reported symptoms, and it is the
-- defect REPLAY_STATUS.md 3.4 predicted from source and called "unobserved".
-- It is observed now.
--
--   WHAT HAPPENED, from the artifacts, not from the run's own record:
--     .debug.log  t=0.111  viewmodel detected at
--                          Players.ArtemChig228…Misc.ViewModelRoot (8 parts)
--                 t=2.062  "appears STATIC after 60 ticks … Adding to
--                          rejection list" -> self.tracked[VIEWMODEL_UID]=nil
--                 t=2.128  viewmodel detected at
--                          Workspace.ViewModels.FirstPerson (27 parts),
--                          logged as "life 1 started" A SECOND TIME
--     .rec line 14  #E {"u":-1,"r":0,…,"src":"Players …ViewModelRoot"}
--         line 15   #P {"u":-1,"r":0,"f":0, 8 parts}
--         line 78   #E {"u":-1,"r":0,…,"src":"Workspace .ViewModels.FirstPerson"}
--         line 79   #P {"u":-1,"r":0,"f":0, 27 parts}     <- NO #C BETWEEN THEM
--         line 81   F2.0967;…;-1~0~~____Bw:                <- 27 unchanged bits,
--                                                             ZERO poses
--
--   D-B  slots 5/6/7 changed MEANING inside revision 0:
--          5 LeftArmWrapped  -> Camera
--          6 RightArmWrapped -> MeshPart
--          7 Camera          -> MeshPart_2
--        "A later #P for the same (u,r,s) SUPERSEDES the earlier one" is a
--        rule for GROWING a slot table, not for redefining one. Slot identity
--        is the entire point of /4 and it did not hold.
--   D-A  the same #P grew the table 8 -> 27 under the same key, and the next
--        frame marked all 27 unchanged. Slots 8..26 had never been given a
--        pose, so the reference decoder refused — correctly — and stopped.
--        A CLEANLY STOPPED RECORDING WAS LESS USABLE THAN A CRASHED ONE.
--
--   WHY ONE CAUSE: `entry.rev` lived only on the entry, and TWO paths deleted
--   the entry outright (`self.tracked[VIEWMODEL_UID] = nil`): the self-heal
--   when the Model is gone, and the static-template rejection. The rebuild
--   then hardcoded `rev = 0`. Player entries were never affected because a
--   player entry is never deleted — this was always viewmodel-only, and the
--   viewmodel is the one entity whose entry is destroyed in normal operation.
--
--   THE FIX, in two independent layers (deliberately — one repairs identity,
--   the other makes the malformed BYTES unreachable even if identity ever
--   breaks again):
--     1. Tracker.revLedger[uid]  — the next revision id a uid may open.
--        Survives entry destruction. `Tracker:_retireEntry` is now the ONLY
--        sanctioned way an entry leaves `self.tracked`; it queues the `#C`
--        on Tracker.pendingClose (which also survives the entry) and burns
--        the id. A (uid, rev) pair is therefore used exactly once per file
--        and a slot table is immutable within it.
--     2. entry.emitted[slot]  — true once a pose for that slot has actually
--        been written into a frame. `changed` is now derived from it, so an
--        `unchanged` bit CANNOT be set for a slot the reader has never been
--        given. Before this, correctness rested entirely on
--        Session:writeFrame's `entSeen[uid] ~= e.rev` forcing a full row —
--        i.e. on the revision counter having advanced. Layer 2 removes that
--        coupling; layer 1 removes the reason it failed.
--
--   PROVEN OFFLINE (see evidence/replay/CAPTURE_LAYER.md 2):
--     * recorder_v2/rec_repair.py re-encodes the SAME 11.8 MB artifact under
--       these rules: 1628/1628 frames decode, was 61/1628. This is a PYTHON
--       re-encoder written to the same rules — it proves the RULES, not this
--       file's Luau.
--     * recorder_v2/verify_capture_layer.py ARM 7 (REVID) drives the REAL
--       patched functions — Tracker.new / _openRev / _retireEntry /
--       drainDeclarations / _entityRecord, all extracted from THIS FILE BY
--       TEXT at run time — in a real Luau VM through the exact
--       t=0.111 / 2.062 / 2.128 lifecycle, and audits the stream it produces
--       the way a decoder would. 20 arms. Its ARM 0 (STATIC) also checks, in
--       the source text, that `_retireEntry` and `reset` remain the ONLY two
--       paths out of `self.tracked`, because that sentence is what the whole
--       fix rests on and no runtime probe can see it.
--   NOT PROVEN: anything about runtime cost in a live client.
--
--   CORRECTED 2026-08-16. Between 2.2.0 and 2.3.1 this block cited a
--   `recorder_v2/verify_rev_identity` script as the Luau-VM proof. THAT FILE
--   NEVER EXISTED — and it is deliberately named here without its extension,
--   because the reference gate below would otherwise fail on this very
--   sentence. A gate you can silence with an exemption flag is a gate this
--   project would eventually silence, so there is no exemption flag.
--   The gate could not see the original claim, because a marker index
--   only checks `[ver/NAME]` tokens — so a header whose markers were all green
--   was still citing a nonexistent artifact as evidence. Both halves are now
--   closed: the proof above is real and runs, and
--   evidence/replay/tools/verify_marker_index.py now ALSO fails when the
--   header names a file that is not on disk.
-- ===========================================================================
--
-- ===========================================================================
-- 2.3.0-alpha — RADIUS-SCOPED SUBJECT CAPTURE.
--
-- Still ROCORDER/4. The frame grammar and every CONSTITUTIVE record are
-- byte-for-byte unchanged, so every existing /4 consumer (mvp/hub/
-- rec_window.py, recorder_v2/v4codec.py, validate_live.py, rec_recover.py,
-- v4_to_v3.py) reads a 2.3 file without a change. What is new is WHAT gets
-- into the stream:
--   * a discovery layer over `workspace` that finds subjects by what MAKES
--     them a subject (a Humanoid, a Bone, a VehicleSeat, a moving assembly),
--     never by tree position. Until 2.2.0 the tracker had exactly two entity
--     sources — `Players:GetPlayers()` and one viewmodel Model — and
--     `workspace:GetDescendants` appeared ZERO times in the whole file, so an
--     NPC, a vehicle or a moving platform was structurally invisible.
--   * a capture RADIUS with hysteresis, so a recording is bounded by what a
--     shot can actually contain instead of by the whole map.
--   * `header.capturePolicy` and `header.streaming`, so a reader always knows
--     which policy produced the file it is holding, and whether the client
--     could even see the whole world when it was made.
--   * `#R` and `#O` annotation records, so a presence gap and a seat change
--     are STATED rather than inferred.
--
-- ---------------------------------------------------------------------------
-- HONESTY NOTE. READ IT; IT IS THE POINT OF THE INDEX BELOW.
--
-- This header has now shipped a false version claim TWICE.
--   * 2.1.0-alpha described the discovery layer, the radius and the two new
--     header blocks while NONE of it existed. `workspace:GetDescendants`
--     appeared zero times in 8,583 lines; the only live "radius" tokens were
--     comments and one UICorner.
--   * 2.2.0-alpha then wrote an honesty note condemning 2.1.0 for exactly
--     that — and repeated it. Its `IMPLEMENTED-IN-2.2.0` index listed seven
--     markers; MEASURED by grep on the shipped file, every one of the seven
--     appeared EXACTLY ONCE, in the index itself, and nowhere in the code.
--     REVID and EMITTED were real work (the D-A/D-B fix landed); DISCOVER,
--     RADIUS, VEHICLE, STREAM and POLICY were prose. A run was interrupted
--     between the documentation and the implementation, which EXPLAINS it and
--     does not excuse the file shipping that way.
--
--   * 2.3.0-alpha got the markers right — all seven sit on real code, MEASURED
--     — and then failed the SAME WAY one level up: its "PROVEN OFFLINE" block
--     cited a `recorder_v2/verify_rev_identity` script, which did not exist,
--     and pointed three times at `CAPTURE_LAYER.md`, which did not exist
--     either. (Extension omitted deliberately — see the 2.2.0 block.)
--     A green marker gate is not a green header. That is why the gate now
--     checks file references too (2.3.1).
--
-- The index below is therefore a CHECKABLE CLAIM, not a summary. Every marker
-- must appear at least twice: once here, once at the code that implements it.
-- `evidence/replay/tools/verify_marker_index.py` fails if any marker appears
-- only in this block, AND fails if this header names a repo file that is not
-- on disk. That check runs as part of the recorder gate. If you add a claim to
-- this header, add the marker to the code and make sure anything you cite
-- exists — or the gate fails and you will find out in seconds rather than in a
-- live recording.
-- ---------------------------------------------------------------------------
--
-- IMPLEMENTED-IN index (grep each marker; the version says when it landed).
--
-- ⚠ 2.4.0 STRENGTHENED WHAT THIS INDEX PROVES, because the previous form was
-- provably weaker than the sentence above it claims. MEASURED: in the shipping
-- 2.3.2 file, all 7 markers, at all 34 occurrences, sat on COMMENT lines — not
-- one marker token was on a line of code — and the gate, which tested only
-- `line number > header_end`, printed "N marker(s) present at real code" and
-- exited 0. A synthetic marker whose entire implementation was one comment line
-- passed it. The features were real; the gate was not what proved it.
--
-- So each entry now carries a machine-readable `symbols:` line, and
-- `evidence/replay/tools/verify_marker_index.py` resolves every one of those
-- identifiers against COMMENT-STRIPPED source. A marker with no `symbols:`
-- line fails, so the check cannot be dodged by omitting it, and a symbol that
-- exists only in prose fails, so this block cannot describe code that is not
-- there. That is the fourth attempt at making this header honest and it is the
-- first one where the claim and the check are the same shape.
--
--   [2.2.0/REVID]     Tracker.revLedger / _openRev / _retireEntry / pendingClose
--       symbols: revLedger, _openRev, _retireEntry, pendingClose
--   [2.2.0/EMITTED]   entry.emitted + Tracker:_entityRecord `changed`
--       symbols: emitted, _entityRecord
--   [2.3.0/DISCOVER]  Subjects.scan — the workspace:GetDescendants pass;
--                     Tracker:discoverTick / applyDiscovery / ensureSubject
--       symbols: Subjects.scan, workspace:GetDescendants, discoverTick,
--                applyDiscovery, ensureSubject
--   [2.3.0/RADIUS]    Tracker:_radiusVerdict / _setScope + CAPTURE_RADIUS /
--                     RADIUS_HYSTERESIS + the capture origin in :snapshot
--       symbols: _radiusVerdict, _setScope, CAPTURE_RADIUS, RADIUS_HYSTERESIS,
--                inScope
--   [2.3.0/VEHICLE]   Subjects.classify -> "vehicle"; _assemblyParts;
--                     Tracker:_seatWatch (the sat-in-a-vehicle decision)
--       symbols: Subjects.classify, _assemblyParts, _seatWatch,
--                GetConnectedParts
--   [2.3.0/STREAM]    _streamingReport + header.streaming + meta.streaming
--       symbols: _streamingReport, StreamingEnabled
--   [2.3.0/POLICY]    _capturePolicy + header.capturePolicy + meta
--       symbols: _capturePolicy, capturePolicy
--   [2.4.0/SCANRADIUS] _captureOrigin / _anchorPos + the distance gate inside
--                     Subjects.scan; Tracker:snapshot's origin
--       symbols: _captureOrigin, _anchorPos, scanRadius, outOfRadius,
--                originMode
--   [2.4.0/NEARFIRST] Subjects.rank + Tracker:applyDiscovery
--       symbols: Subjects.rank, cappedNearestStuds, subjectsDeferred,
--                admittedFarthestStuds
--   [2.4.1/STREAMHONEST] every streaming key is always PRESENT and says which
--                     of "value" / unreadable-from-client / off it is, and the
--                     client graphics quality that gates streaming distance
--                     (T2-25) is stamped alongside it — recorded, never
--                     changed (D-7)
--       symbols: STREAM_UNREADABLE, _clientGraphics, savedQualityLevel,
--                graphicsQualityLevel
--   [2.4.2/SPANEDGE]  a slot's partSpans admit exactly the frames on which it
--                     emits a column. PART_SETTLE became a HOLD on the slot
--                     (`partSettleUntil` / `everPresent` in _entityRecord)
--                     instead of an offset added to the span open time in
--                     _updateSpan, and neither span edge carries an offset now
--       symbols: partSettleUntil, everPresent, PART_SETTLE, partSpanOpen,
--                _updateSpan
--   [2.4.3/JOINTRETRY] a life captured before its rig was assembled no longer
--                     ships a body with an EMPTY joint graph. The respawn path
--                     has no readiness gate and `_appendNewParts` only
--                     re-collects joints when it appended something, so a
--                     bounded retry runs on the existing ~1 Hz rescan throttle
--       symbols: JOINT_RETRY_MAX, _retryJoints, jointRetries, collectJoints,
--                declJoints
--   [2.4.4/NOSELFCERT] the capturePolicy no longer certifies its own code.
--                     The bare literal `discoveryRadiusBounded = true` is
--                     GONE: it could not be false, so it detected an old
--                     recorder and never a regressed one, and the header is
--                     written before any scan has run so nothing here can
--                     derive it. The artifact's own discovery counters carry
--                     the claim instead
--       symbols: _capturePolicy, discoveryScanRadiusStuds, outOfRadius,
--                originMode
--   [2.5.0/FEATHOLE]  a requiredFeature the writer can emit but the header
--                     does not declare is a FILE nobody can read; the list is
--                     built by APPEND so a conditional entry cannot leave a
--                     hole that `#` and JSONEncode silently truncate at
--       symbols: requiredFeatures, formatMajor
--   [2.5.0/JGAP]      the joint half of the scope-exit rule, set in
--                     Tracker:_setScope beside partLost, because an
--                     out-of-scope entity emits no frame at all and
--                     _entityRecord never runs to observe the absence
--       symbols: jLost, _setScope, captureJoints
--   [2.5.0/JLAZY]     `#J` is declared at the width the NEXT FRAME will
--                     reference rather than at save-time width, via
--                     declareJointsUpTo and the per-row `jn`; the JOINTS-OFF
--                     branch still emits the bind graph whole
--       symbols: declareJointsUpTo, jn
--   [2.5.1/EXTRACTOFF] EXTRACT_MODE gained an "Off" choice, gated at the
--                     source: Defer only postponed the queue and the assets
--                     folder still reached 818 MB on a real session
--       symbols: EXTRACT_MODE, EXTRACT_OK
--   [2.5.1/STARTPOS]  the Record tab's "From start" readout: distance from
--                     where Start was pressed and which radius band that is,
--                     measured from _captureOrigin() so it cannot disagree
--                     with the rule
--       symbols: startPos, _captureOrigin
--   [2.5.2/ROSTER]    read-only introspection of the capture layer:
--                     Tracker:rosterSnapshot (one row per tracked entity,
--                     grouped by source, emitting-state taken from
--                     entry.lastSeenClock which the three emit sites
--                     stamp) and Tracker:healthCounters, which
--                     Session:writeHealth now CALLS instead of building
--                     its own copy of the discovery table
--       symbols: rosterSnapshot, healthCounters,
--                ROSTER_ORDER, lastSeenClock, lastDist
--   [2.5.2/RECTAB]    the Record tab rebuilt around that snapshot: a
--                     Capture-health panel (rate, pad fraction, discovery
--                     scan cost in FRAMES, refusal and blindness
--                     counters, and the panel's own repaint cost) and a
--                     live source list grouped players / viewmodel / NPC
--                     rigs / vehicles / skinned / assemblies / camera.
--                     The per-player tap-to-include rows are unchanged
--       symbols: RECTAB, _refreshHealth, _refreshSources, _panelMs
--   [2.5.0/JOINTS]    ROCORDER/5. Per-joint `Motor6D.Transform` in a `^`
--                     section of each entity token, behind CAPTURE_JOINTS.
--                     The format string and requiredFeatures both change so a
--                     /4 reader refuses the file; with the flag off the bytes
--                     are the /4 they always were
--       symbols: CAPTURE_JOINTS, _recFormat, REC_FORMAT_J, jointInsts,
--                jEmitted, jointCols, jointMoved, jointColumns
--   [2.5.2/SCANCOST]  the discovery scan's reported milliseconds are split
--                     into CPU and task.wait() waiting, per phase, and both
--                     are published in every `#H`. `lastScanMs` was WALL time
--                     across deliberate frame waits and was read as a freeze
--       symbols: cpuMs, msYield, msGetDesc, msClassify, msAnchors,
--                scanCpuMs, scanYieldMs, discoveryScanMsMeaning
--   [2.5.2/DEBUGVIEW] the live in-world capture view. A pooled BillboardGui
--                     per tracked subject showing kind / uid / distance /
--                     slots / scope state, colour-coded by radius band, fed
--                     ONLY by Tracker:debugRows so it reports the rule rather
--                     than holding a second opinion of it. Default OFF. The
--                     two radius clamps became one definition
--                     (Tracker.radiusBounds / radiusBand) shared by the rule
--                     and every readout
--       symbols: DEBUG_VIEW, DEBUG_VIEW_MAX, DEBUG_VIEW_HZ, debugRows,
--                radiusBounds, radiusBand, debugView, noWrite
--   [2.5.3/DVALERT]   the debug view's cap may not hide the alarm.
--                     `Tracker:debugRows` sorted nearest-first and cut
--                     the tail, and the two ALERT states are the
--                     farthest rows there are, so the cap dropped
--                     exactly what the view exists to show. MEASURED at
--                     2.5.2: 6 subjects past the leave radius and still
--                     recording, cap 24, ZERO drawn. Alert rows are now
--                     promoted into the window when the cap bites, the
--                     state tree is ONE classifier shared with the
--                     colours, and the banner names what it is hiding
--       symbols: rowState, ROW_ALERT, STATE_TAG, census, hiddenAlert,
--                hiddenBy, promoted
--   [2.5.3/ONEROSTER] one row builder, not two. 2.5.2 landed
--                     Tracker:rosterSnapshot (Record tab) and
--                     Tracker:debugRows (in-world overlay) minutes
--                     apart, each with its own copy of the source
--                     classifier, the lastDist rule, the present-count
--                     and a read-only anchor. rosterSnapshot is now the
--                     only builder; debugRows is a re-sort, a cap and a
--                     census over its rows. Tracker._rosterAnchor is
--                     DELETED -- readers call _liveAnchor(e, true), the
--                     rule itself. The overlay's exempt distance now
--                     goes through _anchorPos, the same resolution
--                     Subjects.scan measures candidates with
--       symbols: rosterSnapshot, debugRows, _liveAnchor, _anchorPos,
--                present, exempt, inScope, band
--   [2.5.3/UNLISTED]  the source list may not hide a row. UI:_refreshSources
--                     and the status-row breakdown both iterated the LITERAL
--                     RECTAB.GROUPS, so a row whose source was not one of its
--                     seven keys was built, counted in total and in emitting,
--                     and DRAWN BY NOTHING -- and the classifier's own
--                     fallback (subjectKind or "subject") produces exactly
--                     such a key. RECTAB.groupList derives the list from the
--                     rows instead, and an unlisted source gets its own
--                     header marked UNLISTED SOURCE in danger colour, so the
--                     fault announces itself rather than eating a row.
--                     MEASURED in verify_oneroster.py arm M3: 2 entities
--                     tracked, the literal-iterating reader draws 1
--       symbols: groupList, GROUPS, unlisted, seenHead
--   [2.5.3/CAMTICK]   the camera's "emitting" was INFERRED and is now
--                     MEASURED. Every other row derives it from
--                     entry.lastSeenClock, which the emit path stamps; the
--                     camera had no counter, so the panel printed "emitting"
--                     whenever a session existed -- the SETTING, not the
--                     WRITE. captureCameraStr returns nil when
--                     workspace.CurrentCamera is nil and that frame gets no
--                     chunk. The tick loop now stamps camLastClock/camTicks
--                     on the one line that appends the column, and the panel
--                     reads it through the same freshness window every row
--                     uses
--       symbols: camLastClock, camTicks, cameraEmitting, cameraTicks
--   [2.5.0/JIDENT]    the joint INDEX is an identity and is append-only.
--                     Tracker:_mergeJoints keeps every index a previous
--                     collection established, refines in place and appends;
--                     a vanished joint keeps its index and reports absent.
--                     Without it a re-emitted `#J` could reorder the array and
--                     silently redefine every joint column already written —
--                     D-B, one index space over
--       symbols: _mergeJoints, _jointKey, jointInsts
--
-- WHAT 2.5.0 DOES NOT DO, stated so nobody reads it into the list above:
--   * it does not know that `Motor6D.Transform` reads back as the animated
--     pose on a live client. Nothing here has ever run in a client. The `#H`
--     `joints.cols` / `joints.moved` pair exists so the FIRST live /5
--     recording answers that out loud instead of looking healthy.
--   * no importer reads the `^` section yet. The flag is OFF by default and
--     the file only becomes /5 when a user turns it on.
--   * nothing here has run in a live client. The offline harness drives the
--     real functions, extracted from this file by text, in a Luau VM.
--
-- Full reasoning, the survey measurements it was sized from, and the exact
-- paste-and-run validation the user must do:
--   RO3D/RO3D Bundle/evidence/replay/CAPTURE_LAYER.md

-- 2.3.1-alpha — HEADER HONESTY. No behaviour change: not one line of recording
-- code differs from 2.3.0-alpha. What changed is that two claims in the header
-- above cited artifacts that did not exist, and the gate that was supposed to
-- catch exactly this could not see them. Both are closed. See the CORRECTED
-- note in the 2.2.0 block and the honesty note in the 2.3.0 block.
-- 2.3.2-alpha — COMMENT CORRECTION ONLY. No behaviour change: not one line of
-- recording code differs from 2.3.1-alpha, and the bytes this file writes are
-- unchanged. What changed is a CROSS-COMPONENT CLAIM. Clause 3 of the radius
-- rule at `Tracker:_radiusVerdict` asserted that "the importer therefore sees a
-- closed span and a keyed-off visibility window". The Blender importer reads
-- ROCORDER/3 only and refuses a /4 file outright, so it never sees this stream;
-- the bridge is `recorder_v2/v4_to_v3.py`. Checking the claim against the real
-- bridge found that the whole-entity radius gap DID survive it — the recorder
-- was right about the part that is its own — while PARTIAL presence was erased
-- and never-posed slots were written at the world origin (27 and 76,560 times
-- on the two real recordings). The converter is fixed and gated; this file only
-- stops asserting something about a neighbour that had not been measured.
-- See the CORRECTED IN 2.3.2 note at the [2.3.0/RADIUS] site,
-- evidence/replay/CAPTURE_LAYER.md 3, and
-- evidence/replay/blender/results/GAP_FINDINGS.md.

-- ===========================================================================
-- 2.4.0-alpha — THE RADIUS RULE IS NOW IMPLEMENTED WHERE SUBJECTS ARE CHOSEN.
--
-- Still ROCORDER/4. No CONSTITUTIVE record changed. What changed is WHICH
-- subjects reach the file, and one long-undocumented token is now written down.
--
-- ---------------------------------------------------------------------------
-- WHAT WAS WRONG, MEASURED, and it is worse than "a missing feature".
--
-- Every version from 2.3.0 shipped a header saying "a capture RADIUS with
-- hysteresis, so a recording is bounded by what a shot can actually contain
-- instead of by the whole map", a settings string saying of MAX_SUBJECTS "the
-- nearest win; the rest are counted and reported, not dropped silently", a
-- `capturePolicy` block stamped into every file, and a marker gate that passed.
-- MEASURED against the code those four described:
--
--   * `Subjects.scan` — the function that decides which subjects exist —
--     contained exactly ONE `Magnitude` reference, `(pos - was).Magnitude
--     > 0.15`, which is a MOVEMENT test for loose assemblies. There was no
--     distance-from-origin test and no reference to CAPTURE_RADIUS anywhere in
--     it.
--   * `Tracker:applyDiscovery` cut the candidate list at MAX_SUBJECTS in
--     `ipairs(cands)` order, and `cands` was built by `for a, kind in
--     pairs(anchors)` — HASH ORDER OVER INSTANCE POINTERS. Not distance, and
--     not even stable between two runs of the same world.
--   * Distance was consulted only by `Tracker:_radiusVerdict`, at EMIT time,
--     AFTER the subject already existed and had already been declared into the
--     file with `#E`/`#P`/`#J` and had its assets enqueued.
--
--   In a probe world with 4 NPCs at ~50 studs and 60 at ~5,000 studs,
--   MAX_SUBJECTS=4, CAPTURE_RADIUS=300, IDENTICAL ON THREE CONSECUTIVE RUNS:
--       cap=4  tracked=4  within 300 studs = 0  emitting columns = 0
--       #E written = 4    #P written = 4
--   THE RECORDER TRACKED AND DECLARED FOUR SUBJECTS 5,000 STUDS AWAY AND
--   RECORDED NONE OF THE FOUR STANDING NEXT TO THE CAMERA.
--
--   Selection was latent at the default (world subject counts are 45/28/68/28
--   across the four surveyed games, so only Brookhaven's 68 exceeds 64), but
--   DECLARATION fired always: MEASURED from the survey, Matchmaking declares
--   39 subjects of which 6 are within 300 studs; Brookhaven 58 vs 31.
--
-- Note what this is an instance of, because it is the failure mode this whole
-- track is organised around: the code was not merely missing, it was
-- CONTRADICTED by four separate pieces of bookkeeping that all passed their own
-- checks. The next recording taken under it would have been cited as validating
-- a policy that did not exist.
-- ---------------------------------------------------------------------------
--
-- WHAT 2.4.0 DOES:
--   1. `_captureOrigin()` — ONE definition of the capture origin (camera, then
--      the local character's HumanoidRootPart), called by BOTH `Subjects.scan`
--      and `Tracker:snapshot`. Before, the origin existed only inside snapshot
--      and discovery had no concept of it, which is why the two halves could
--      not agree. Unreadable origin -> HOLD, never invent, and count it.
--   2. A distance gate INSIDE `Subjects.scan`, placed before the part walk so
--      the scan's cost tracks the shot rather than the map. It admits out to
--      the LEAVE radius (R x H) on purpose: it is a PRE-FILTER, and a
--      pre-filter tighter than the rule it feeds would starve that rule.
--      `_radiusVerdict` still owns enter-at-R / leave-at-R*H, unchanged.
--   3. `Subjects.rank` — the cap, nearest-first, deterministic (ties break on
--      path, so two passes over an unchanged world return the identical list).
--      An already-tracked subject keeps its place (scope is NOT a lifecycle
--      event) but still consumes budget. A candidate in the hysteresis band
--      that is not yet tracked is DEFERRED, not declared — which also closes
--      the "declared, zero columns, nothing in the stream saying why" case.
--   4. Every refusal is COUNTED and the NEAREST refused distance is kept, into
--      `#H`, `header.streaming` and the debug log. A cap that drops a subject
--      45 studs from the camera now says so.
--   5. The `!` keyframe flag is written into the grammar block above. It has
--      been in every /4 file since 2.0.0 and appeared in no grammar.
--
-- PLAYERS ARE UNAFFECTED AND THAT IS THE POINT: they never come from
-- `Subjects.scan` at all (they come from `Players:GetPlayers()` in
-- `Tracker:snapshot`), and `_radiusVerdict` returns true for anything that is
-- not `isSubject`. A player at 5,000 studs is recorded. MEASURED reason,
-- survey at r=300: Jailbreak's client sees 10 characters and only 2 are within
-- 300 studs; Blox Fruits' farthest player is 6,319 studs out.
--
-- THE DEFAULT RADIUS, and it is not 300 because 300 is a round number.
-- MEASURED parts/frame by radius, survey v1.2.0, four live games:
--     game        100   150   200  [300]   500   750  1000  whole map
--     Matchmaking 236   271   271   271    271   271   271    1,017
--     Blox Fruits  43    65   201   286    387   387   387      637
--     Brookhaven   97   252   281   463    637   750  2,339    2,359
--     Jailbreak    40    40    40    40    133   168   168      672
-- 300 sits where the curve is still flat in the two games that plateau
-- (Matchmaking is saturated by 150, Jailbreak by 100) and still cheap in the
-- one that explodes: Brookhaven pays 5.05x from 300 to 1000, for scenery no
-- shot contains. Below ~150 subjects plainly in shot start being lost; above
-- ~500 you pay for a map. INFERRED from those MEASURED rows. Re-derive with
-- evidence/replay/tools/capture_basis.py.
--
-- PROVEN OFFLINE: evidence/replay/recorder_v2/verify_capture_layer.py drives
-- `_captureOrigin`, `_anchorPos`, `Subjects.scan` and `Subjects.rank` —
-- EXTRACTED FROM THIS FILE BY TEXT AT RUN TIME, not copy-pasted — in a real
-- Luau VM, and the radius arms audit DECODED FRAME BYTES rather than tracker
-- state. NOT PROVEN: nothing in 2.4.0 has run in a live client either.
-- ===========================================================================
-- 2.4.1-alpha — REPORTING ONLY. Not one line of the recording, discovery,
-- radius or encode path changed. `_streamingReport` no longer lets an
-- unreadable property vanish (MEASURED: 4 of the 5 streaming properties read
-- `err` in 9 of 9 passes on a live Jailbreak client, and the old nil/""
-- fallbacks made that indistinguishable from "not recorded"), and the client
-- graphics quality — which T2-25 measured to gate streaming distance, and
-- which MOVED mid-session in that same capture — is now stamped into the
-- header, the meta sidecar and the debug log. See [2.4.1/STREAMHONEST].
-- The product boundary this serves is written where a user meets it:
-- ROCORDER/README.md, "Streaming games".
-- ===========================================================================
-- 2.4.2-alpha — THE SIDECAR AND THE STREAM NOW AGREE. One behaviour change,
-- in the presence-span emitter, and it is a RECORDING change: see
-- [2.4.2/SPANEDGE] at `PART_SETTLE` / `Tracker:_updateSpan`.
--
-- MEASURED on a delivered artifact, not inferred from this file: `rivGAP300`,
-- uid 1182978458, `.rig.json` revision 6 declares fromT 366.4738 (frame 10995)
-- and partSpans that all start at 367.59728 (frame 11029), while the `.rec`
-- columns resume at frame 11024. FIVE FRAMES on which the stream carries a
-- pose and the sidecar says HIDDEN — and the importer honours the sidecar.
-- The 0.16628 s splits exactly:
--     0.12000  PART_SETTLE, which was ADDED to the span's open time while the
--              column was already being written. Fixed here.
--     0.04628  the G15 two-clock skew, fixed in 2.0.0 — that file is /3.
-- It mattered more than one respawn: with [2.3.0/RADIUS] live, EVERY return
-- from capture scope re-opens every slot's span, so this ran on every return.
--
-- PART_SETTLE is now a HOLD on the SLOT rather than an offset on the SPAN: for
-- its window a newly-arrived slot is reported ABSENT, so the assembly
-- transient is in NEITHER the stream nor the sidecar instead of being in one
-- and denied by the other. A slot that has been present before is not held.
--
-- PROVEN OFFLINE, before/after on one instrument:
-- `evidence/replay/recorder_v2/verify_span_edge.py` extracts `_entityRecord`,
-- `_updateSpan`, `_initSpans`, `_spansSnapshot`, `_setScope` and `packBits`
-- FROM THIS FILE BY TEXT, runs them in a Lua VM, WRITES a `.rec` and a
-- `.rig.json`, and then hands those two FILES to a checker that decodes the
-- presence bitmap and applies the importer's own frame arithmetic. On the
-- 2.4.1 source: radius return FAILS by 4 frames on every slot, a mid-life
-- attach FAILS by 4, and a part that flickers inside the settle window emits
-- 2 columns it has no span for. On this source all four arms pass, and the
-- negative control (one span shifted by one frame) still fails as it must.
-- NOT PROVEN: nothing in 2.4.x has run in a live client.
-- ===========================================================================
-- 2.4.3-alpha — A LIFE IS NO LONGER SEALED WITH A BODY AND NO SKELETON.
-- One behaviour change, on the rescan throttle: see [2.4.3/JOINTRETRY] at
-- `Tracker:_retryJoints`.
--
-- MEASURED by decoding a delivered artifact, not inferred from this file.
-- `rivGAP300.rig.json`, 66 players, 422 revisions: SIX revisions declare all
-- sixteen R15 body part names and ZERO joints — uid 4990658084 rev 2, uid
-- 1182978458 revs 7/8/10, uid 7663727202 rev 21, uid 5155451383 rev 16
-- (1-based). Joint-count histogram over the same 422: 15 x309, 5 x29, 4 x15,
-- 1 x13, 2 x10, 8 x8, 11 x8, 0 x6, 13 x5, 3 x4, 14 x4, 12 x3, 10 x3, 7 x3,
-- 9 x2. Two facts name the code path: all six report rigType="Custom" while
-- carrying the full R15 name set, and ALL SIX ARE RESPAWN LIVES — not one is
-- a first life.
--
-- `Tracker:ensure` refuses to capture until a HumanoidRootPart and a Motor6D
-- exist. `Tracker:_rebuildRefs` — the respawn path — has no such gate and runs
-- `captureRig` the instant the Character identity changes, so it can snapshot
-- a body with no joint graph. Nothing repaired it afterwards because the only
-- later `collectJoints` call sits behind `added > 0` in `_appendNewParts`, and
-- a respawn appends nothing.
--
-- Downstream this is not cosmetic: the importer parents bones through the
-- joint list, so such a revision imports as fifteen PARENTLESS bones. It is
-- also what forced the life-boundary object split that REPLAY_STATUS §3.15
-- misread as "15 objects never return" — a claim retracted in Round 12.
--
-- PROVEN OFFLINE, before/after on one instrument:
-- `evidence/replay/recorder_v2/verify_rig_joints.py` extracts `collectJoints`,
-- `Tracker:_appendNewParts` and `Tracker:_retryJoints` FROM THIS FILE BY TEXT,
-- drives them over a character that gains its Motor6Ds late, WRITES a
-- `.rig.json`, and hands that FILE to a checker that knows nothing else — the
-- same checker that fails the real delivered `rivGAP300.rig.json` on all six.
-- NOT PROVEN: nothing in 2.4.x has run in a live client.
-- ===========================================================================
-- 2.4.4-alpha — THE HEADER STOPS VOUCHING FOR THE CODE. No behaviour change
-- in the recorder; ONE KEY IS REMOVED FROM THE `#H` capturePolicy, which is a
-- FORMAT change and is why this is a version bump rather than a comment edit:
-- see [2.4.4/NOSELFCERT] at `_capturePolicy`.
--
-- `discoveryRadiusBounded = true` was a hard-coded literal. MEASURED, Round
-- 12: no code path could make it false, so it distinguished a recorder OLDER
-- than 2.4.0 from a newer one and nothing else — a recorder that had the
-- distance test removed from `Subjects.scan` would go on stamping `true`, and
-- the one downstream check that read it would go on passing. It also cannot be
-- derived at the point it was written: `_capturePolicy` runs at session START,
-- before a scan exists. Deriving it from `cfg.CAPTURE_RADIUS` instead would
-- only re-detect configuration, not the code.
--
-- RETRACTED, Round 13. This paragraph used to read: "the claim now rests on
-- `discovery.outOfRadius` — a number, 0 included, ABSENT when no distance test
-- ran — with `discovery.originMode`." THAT PREMISE IS FALSE and it was written
-- into five places at once. `outOfRadius = 0` and `originMode` are fields of
-- the `stats` TABLE LITERAL built in `Subjects.scan` BEFORE the descendant
-- loop; the only conditional write is `stats.outOfRadius += 1`, downstream of
-- the distance comparison. Delete the comparison and the scan STILL returns
-- `outOfRadius = 0` with an `originMode`. Those fields are absent when no SCAN
-- ran, not when no DISTANCE TEST ran. MEASURED: criterion 2 keyed on them
-- returned PASS for a regressed recorder, and so did the gate that was
-- supposed to be arming it.
--
-- The claim now rests on the SEPARATION a distance test produces in the
-- VALUES, which a scan that does not perform it cannot manufacture:
--
--     farthestKeptStuds <= radiusStuds * hysteresis < nearestRejectedStuds
--
-- `farthestKeptStuds` is assigned inside the ADMITTED branch, so with the
-- comparison gone it becomes the farthest candidate in the world and leaves
-- the bound. `nearestRejectedStuds` is assigned inside the REFUSED branch,
-- which is reachable only THROUGH the comparison. Both travel in
-- `header.streaming` via `_streamingReport`; `Subjects.rank`'s
-- `admittedFarthestStuds` carries the same bound per health tick in `#H`, from
-- a different function, and every sample is checked on its own.
--
-- An absent `discoveryRadiusBounded` is NO CLAIM, not a failure, so recordings
-- from this version validate on their distances.
--
-- PROVEN OFFLINE: `evidence/replay/recorder_v2/verify_bounded_gate.py` v2 —
-- 15 arms that are `.rec` FILES in `results/fixtures/bounded/`, 4 header-shape
-- arms, plus 6 that feed its source-locator each state it must tell apart. The
-- regressed file is written by running a transcription of this admit loop with
-- `if dist > scanRadius then admitted = false end` DELETED, so it is a
-- measurement rather than a guess about what a regression looks like. MEASURED:
-- the Round-12 criterion passed NINE of those fifteen, including that one.
-- `verify_capture_layer.py` ARM 6 is the second site and asserts the key is
-- ABSENT, so re-adding a self-certifying literal turns it red.
-- NOT PROVEN: nothing in 2.4.x has run in a live client.
local ROCORDER_VERSION = "2.5.2-alpha"
local REC_FORMAT       = "ROCORDER/4"
-- [2.5.0/JOINTS] The format string describes the FILE, not the writer. A file
-- whose frame lines carry a joint section IS a different format and says so;
-- a file recorded with CAPTURE_JOINTS off has THE FRAME STREAM byte-for-byte
-- unchanged, and still says ROCORDER/4.
-- NOT "every constitutive record", and NOT the whole file.  THIS SENTENCE
-- SAID "every CONSTITUTIVE record" AND THAT IS MEASURED FALSE: the header's
-- `capturePolicy.jointPosesNote` differs, AND `#J` -- which IS constitutive --
-- can declare MORE joints than 2.4.4-alpha does, because `_appendNewParts`
-- calls `_mergeJoints` unconditionally.  See the three-part correction in the
-- [2.5.0/JOINTS] block at the top of this file; part three is OPEN.
-- Choosing the string from the CONTENT is still the only version scheme under
-- which turning the flag off does not strand every tool in the tree.
local REC_FORMAT_J     = "ROCORDER/5"
local function _recFormat(cfg)
    return (cfg and cfg.CAPTURE_JOINTS) and REC_FORMAT_J or REC_FORMAT
end
local RIG_FORMAT       = "ROCORDER-RIG/4"
local META_FORMAT      = "ROCORDER-META/2"

if _G.ROCORDER then
    print("[ROCORDER] reload guard: tearing down previous instance v"
        .. tostring(_G.ROCORDER.version or "?"))
    if _G.ROCORDER.Stop then pcall(function() _G.ROCORDER:Stop() end) end
    if _G.ROCORDER._destroy then pcall(function() _G.ROCORDER:_destroy() end) end
    _G.ROCORDER = nil
end

local Players            = game:GetService("Players")
local RunService         = game:GetService("RunService")
local UserInputService   = game:GetService("UserInputService")
local StarterGui         = game:GetService("StarterGui")
local HttpService        = game:GetService("HttpService")
local TweenService       = game:GetService("TweenService")
local MarketplaceService = game:GetService("MarketplaceService")
local AssetService       = game:GetService("AssetService")
local ContentProvider    = game:GetService("ContentProvider")

local fmt = string.format

----------------------------------------------------------------
-- Executor IO probes
----------------------------------------------------------------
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
local ASSETS_FOLDER = FOLDER .. "/assets"
-- New (1.24.0) per-recording subfolder root. Each recording lives in its own
-- folder under here so one drag = one full session (.rec + .rig.json +
-- .meta.json + .debug.log). Old-layout flat recordings in FOLDER itself stay
-- readable (the Files tab scans both locations).
local RECORDINGS_FOLDER = FOLDER .. "/recordings"
if not isfolder(FOLDER) then makefolder(FOLDER) end
if not isfolder(RECORDINGS_FOLDER) then pcall(makefolder, RECORDINGS_FOLDER) end

-- Executor HTTP request function (for authenticated asset downloads). These
-- run in the real client session, so they reach assets Blender's anonymous
-- urllib can't (it gets 401). Names vary across executors.
local httpRequest = (syn and syn.request)
    or (http and http.request)
    or http_request
    or request
    or (fluxus and fluxus.request)

-- Names of executor functions that return the bytes of an asset the client
-- already has loaded. Different executors expose different names; we probe all.
local getCustomAsset  = getcustomasset or get_custom_asset
    or (syn and syn.protect_gui and syn.getcustomasset)
local getSynAsset     = getsynasset
local readCustomAsset = readcustomasset    -- direct bytes (rare)
local readAsset       = readasset           -- some forks
local getAssetBytes   = (Xeno and Xeno.getAssetBytes) or get_asset_bytes
local _diagPrinted    = false

-- Clipboard write (1.24.0, "Show in folder" button). Most modern executors
-- expose `setclipboard` directly; some use `toclipboard` or namespace it.
-- All of these accept a single string argument.
local setClipboard = setclipboard or (syn and syn.write_clipboard)
    or toclipboard or set_clipboard

-- Executor-name detection (1.24.1). Used by the Files-tab "Folder" button
-- to compose a Windows-shell-friendly path the user can paste into Explorer:
--   %LOCALAPPDATA%\<Executor>\workspace\ROCORDER\recordings\<base>
-- Tries every API we know of, with global-table heuristics as a last resort.
-- Returns nil if unknown — caller falls back to copying just the relative
-- path with a heads-up notification.
local function detectExecutorName()
    for _, fn in ipairs({
        identifyexecutor, getexecutorname, get_executor_name,
        getidentity, get_identity,
    }) do
        if fn then
            local ok, a, b = pcall(fn)
            if ok then
                if type(a) == "string" and a ~= "" then return a end
                if type(b) == "string" and b ~= "" then return b end
            end
        end
    end
    if Xeno     then return "Xeno"     end
    if syn      then return "Synapse"  end
    if KRNL_LOADED or krnl then return "Krnl" end
    if Fluxus or fluxus    then return "Fluxus" end
    if Synapse             then return "Synapse" end
    if potassium           then return "Potassium" end
    return nil
end

-- Compose a path the user can paste into the Windows shell. `relativePath`
-- is a ROCORDER-rooted relative path like "ROCORDER/recordings/foo".
-- Returns a `%LOCALAPPDATA%\<exec>\workspace\<rel>` string when we know the
-- executor, the raw relative path otherwise.
local function workspaceShellPath(relativePath)
    local rel = relativePath:gsub("/", "\\")
    local exec = detectExecutorName()
    if exec then
        return fmt("%%LOCALAPPDATA%%\\%s\\workspace\\%s", exec, rel)
    end
    return rel
end

-- Try every in-memory path we know about. The DIAG on first call now ALWAYS
-- prints — success, error, or wrong type — so we can see what the executor
-- actually does. The previous version hid failures, which is why the log
-- showed no DIAG line at all even though getcustomasset=yes.
local function readFromContentProvider(assetId, dbg)
    local rbxUrl = "rbxassetid://" .. assetId

    -- 1) Direct bytes getters.
    for fname, fn in pairs({
        readcustomasset = readCustomAsset, readasset = readAsset,
        getAssetBytes   = getAssetBytes,
    }) do
        if fn then
            local ok, data = pcall(fn, rbxUrl)
            if not _diagPrinted and dbg then
                _diagPrinted = true
                if ok then
                    dbg(fmt("  DIAG: %s(%s) -> type=%s len=%s",
                        fname, rbxUrl, type(data),
                        tostring(type(data) == "string" and #data)))
                else
                    dbg(fmt("  DIAG: %s(%s) -> ERRORED: %s",
                        fname, rbxUrl, tostring(data)))
                end
            end
            if ok and type(data) == "string" and #data > 0 then
                return data, fname
            end
        end
    end

    -- 2) Path-returning forms.
    for fname, fn in pairs({
        getcustomasset = getCustomAsset, getsynasset = getSynAsset,
    }) do
        if fn then
            local ok, localPath = pcall(fn, rbxUrl)
            if not _diagPrinted and dbg then
                _diagPrinted = true
                if ok then
                    local typ = type(localPath)
                    local sample = (typ == "string") and localPath:sub(1, 200) or "<not string>"
                    dbg(fmt("  DIAG: %s(%s) -> type=%s value='%s'",
                        fname, rbxUrl, typ, sample))
                else
                    dbg(fmt("  DIAG: %s(%s) -> ERRORED: %s",
                        fname, rbxUrl, tostring(localPath)))
                end
            end
            if ok and type(localPath) == "string" and #localPath > 0 then
                if readfile then
                    -- The returned path could be:
                    --   "rbxasset://Xeno/asset_<id>.bin"
                    --   "rbxasset://temp/<file>"
                    --   "rbxasset://<file>"
                    --   "content://..."
                    --   raw filesystem path
                    -- Try all common shapes — first reader to succeed wins.
                    local candidates = { localPath }
                    local stripped = localPath:gsub("^rbxasset://", "")
                    if stripped ~= localPath then
                        candidates[#candidates + 1] = stripped
                    end
                    candidates[#candidates + 1] = "asset_" .. assetId .. ".bin"
                    candidates[#candidates + 1] = assetId
                    for _, p in ipairs(candidates) do
                        local okr, data = pcall(readfile, p)
                        if okr and type(data) == "string" and #data > 0 then
                            if dbg then
                                dbg(fmt("  DIAG: SUCCESS via %s using readfile('%s') %d bytes",
                                    fname, p:sub(1, 80), #data))
                            end
                            return data, fname .. ":" .. p:sub(1, 60)
                        end
                    end
                    if dbg then
                        dbg(fmt("  DIAG: %s returned '%s' but readfile failed "
                            .. "for all %d candidate shapes for asset %s",
                            fname, localPath:sub(1, 80), #candidates, assetId))
                    end
                end
            end
        end
    end
    return nil
end

-- Forward-declared so rec methods (defined before the UI section) can call
-- Indicator:refresh() — the actual table is assigned later in the UI section.
local Indicator

----------------------------------------------------------------
-- Settings: defs, defaults, load/save
----------------------------------------------------------------
-- Each def: key, type (number/bool/key/choice), default, label, desc, group,
--           plus per-type extras (min, max, int for numbers; choices for choice).
-- An item flagged advanced=true is hidden behind the Settings tab's
-- "Show advanced settings" toggle so casual users aren't drowned in knobs.
local SETTING_DEFS = {
    -- Capture: basics first, advanced last
    { key="TICK_RATE",       type="number", default=30,   label="Tick Rate (Hz)",
      desc="Samples per second.",                                  group="Capture",
      min=1,   max=240, int=true },
    { key="MAX_DISTANCE",    type="number", default=0,    label="Max Distance (studs)",
      desc="Skip PLAYERS beyond this distance from the camera. 0 = unlimited. "
        .. "Legacy knob, kept because existing settings.json files set it; it "
        .. "is NOT the capture radius. CAPTURE_RADIUS scopes discovered "
        .. "subjects (NPCs, vehicles, assemblies) and never culls a player.",
      group="Capture",
      min=0,   max=100000, int=true },
    -- 2.3.0: the radius rule. Defaults justified from the four-game survey in
    -- evidence/replay/survey/results — see CAPTURE_LAYER.md 3.
    { key="CAPTURE_RADIUS",  type="number", default=300,  label="Capture Radius (studs)",
      desc="Discovered subjects (NPC rigs, vehicles, moving assemblies) are "
        .. "recorded while within this distance of the capture origin and stop "
        .. "being recorded when they leave it. PLAYERS ARE ALWAYS RECORDED "
        .. "regardless. MEASURED across four live games: at 300 studs the "
        .. "busiest world in the survey (Brookhaven) holds 463 parts/frame, "
        .. "under Blender's measured 2,000-object comfort line; at 1000 studs "
        .. "the same world holds 2,339 and is over it.",
      group="Capture", min=25, max=10000, int=true },
    { key="RADIUS_HYSTERESIS", type="number", default=1.2, label="Radius Hysteresis (x)",
      desc="A subject ENTERS scope at CAPTURE_RADIUS and only LEAVES at "
        .. "CAPTURE_RADIUS x this. Without the gap a subject sitting on the "
        .. "boundary flips its presence bitmap every tick.",
      group="Capture", min=1.0, max=3.0, advanced=true },
    { key="SUBJECT_KINDS",   type="choice", default="Rigs+Vehicles",
      label="Subject Kinds",
      desc="What the discovery layer records besides players.\n"
        .. "<b>Rigs</b> — anything with a Humanoid or Bones (NPCs, mounts, "
        .. "skinned props).\n"
        .. "<b>Rigs+Vehicles</b> (default) — plus assemblies carrying a "
        .. "VehicleSeat.\n"
        .. "<b>Rigs+Vehicles+Assemblies</b> — plus any unanchored assembly "
        .. "that MOVED between two discovery passes (platforms, debris, loose "
        .. "physics props). Costs the most and is the least likely to matter.",
      group="Sources", choices={ "Rigs", "Rigs+Vehicles", "Rigs+Vehicles+Assemblies" } },
    { key="MAX_SUBJECT_PARTS", type="number", default=128,
      label="Max Parts Per Subject",
      desc="A discovered subject with more BaseParts than this is REFUSED and "
        .. "counted, never silently truncated. MEASURED reason: Brookhaven "
        .. "parents a Humanoid inside a HOUSE, so the survey's subject walk "
        .. "returned a 1,567-part 'rig' that alone is 67% of everything within "
        .. "1,000 studs. The largest legitimate subject in four games was 61 "
        .. "parts. Never applies to players.",
      group="Capture", min=8, max=4096, int=true, advanced=true },
    { key="MAX_SUBJECTS",    type="number", default=64,   label="Max Subjects",
      desc="Cap on how many NEW subjects may start being tracked. The "
        .. "NEAREST win — candidates are ordered by distance from the capture "
        .. "origin before the cut, and the refusals are counted with the "
        .. "nearest refused distance in every #H record and the debug log. "
        .. "Never applies to players. NOT A HARD LIMIT ON THE TOTAL: a subject "
        .. "already being tracked is never evicted to make room, because "
        .. "evicting it would retire its entry and split one NPC into two "
        .. "armatures downstream — so if the count is lowered, or subjects are "
        .. "tracked and then the cap is exceeded, the admitted set stays above "
        .. "it until they leave. MEASURED: MAX=3 with 5 already-tracked "
        .. "subjects tracks 5. (Through 2.3.2 this sentence claimed "
        .. "'the nearest win' while the code cut a HASH-ORDERED list and "
        .. "reported nothing; 2.4.0 is where that half became true, and "
        .. "2.4.2 is where the 'cap' half stopped overstating itself.)",
      group="Capture", min=0, max=1024, int=true, advanced=true },
    { key="DISCOVER_INTERVAL", type="number", default=3.0,
      label="Discovery Rescan (s)",
      desc="Seconds between full workspace:GetDescendants discovery passes. "
        .. "The pass runs in its own coroutine and yields every 2,000 "
        .. "instances, so it never blocks a sample; its cost is MEASURED into "
        .. "the #H health records as discoverMs.",
      group="Capture", min=0.5, max=60, advanced=true },
    -- INCLUDE_LOCAL is a per-source toggle (whether YOU get recorded at all),
    -- so it belongs in Sources rather than the Capture knobs. Lives there
    -- in the UI; the setting key + group string drives both placement and
    -- the SETTINGS_TAB_OMIT { Sources = true } filter.
    { key="DEBUG",           type="bool",   default=true, label="Write Debug Log",
      desc="Write a verbose .debug.log next to each recording.",   group="Capture" },
    { key="DOWNLOAD_ASSETS", type="bool",   default=true, label="Download Assets",
      desc="At Stop, fetch any remaining meshes/textures into ROCORDER/assets "
        .. "so Blender imports offline. Uses the executor's auth (succeeds "
        .. "where Blender's anonymous downloads 401).",
      group="Capture" },
    { key="EXTRACT_MODE",    type="choice", default="Quiet", label="Asset Extract Timing",
      desc="When to extract meshes/textures from the engine.\n"
        .. "<b>Quiet</b> (default) — only during idle frames. Minimises stutter.\n"
        .. "<b>Live</b> — no throttle. Faster but may stutter in competitive games.\n"
        .. "<b>Defer</b> — hold queue until Stop. Zero in-game stutter.",
      group="Capture",
      choices={ "Off", "Quiet", "Live", "Defer" } },
    { key="POS_PRECISION",   type="number", default=3,    label="Position Decimals",
      desc="Decimal places for positions (studs).",                group="Capture",
      min=0,   max=6,   int=true, advanced=true },
    { key="ROT_PRECISION",   type="number", default=5,    label="Rotation Decimals",
      desc="Decimal places for quaternion components.",            group="Capture",
      min=0,   max=8,   int=true, advanced=true },
    { key="FLUSH_INTERVAL",  type="number", default=0.5,  label="Flush Interval (s)",
      desc="Seconds between disk writes.",                         group="Capture",
      min=0.05, max=10, advanced=true },
    { key="MAX_CATCHUP_SEC", type="number", default=5.0,  label="Max Catchup (s)",
      desc="Cap on how many tick slots one sample may stand for after a stall. "
        .. "ROCORDER/4 no longer writes a duplicate frame per slot — it writes "
        .. "one frame carrying the slot count — so this is a cap on the *k "
        .. "multiplier, not on bytes.",                             group="Capture",
      min=0,   max=60, advanced=true },
    -- 2.0.0: ROCORDER/4 knobs.
    { key="ELIDE_UNCHANGED", type="bool", default=true, label="Elide unchanged columns",
      desc="Omit a part's pose when it is byte-identical to the same slot's "
        .. "pose in the previous emitted frame; the per-frame `unchanged` "
        .. "bitmap says which. MEASURED on the Rivals session: 16.797% of "
        .. "kept part-columns. Turn OFF to make every frame independently "
        .. "decodable without carrying state forward.",             group="Capture",
      advanced=true },
    { key="LOG_TICK_SKEW",  type="bool", default=false, label="Log per-tick clock skew",
      desc="Write one debug line per tick with (now - scheduledTickTime). The "
        .. "aggregate (count/mean/max/histogram) is ALWAYS recorded in the #H "
        .. "health records and the meta sidecar; this switch adds the raw "
        .. "per-tick trace, which is ~1 MB per 10 minutes.",         group="Capture",
      advanced=true },
    { key="KEYFRAME_SEC",   type="number", default=5.0, label="Keyframe Interval (s)",
      desc="How often to write a frame in which EVERY entity is spelled out in "
        .. "full, marked with a trailing '!'. A reader can begin decoding at "
        .. "any keyframe instead of from the top of the file, which is what "
        .. "keeps random access possible once unchanged columns are elided. "
        .. "MEASURED cost on the Rivals session: 134 of 12,834 frames (1.04%), "
        .. "+574,759 B = +0.122%.",                                  group="Capture",
      min=0.5, max=60, advanced=true },
    { key="HEALTH_INTERVAL", type="number", default=5.0, label="Health Record (s)",
      desc="Seconds between in-band #H health records. These are what make an "
        .. "unhealthy session impossible to mistake for a clean one — they are "
        .. "written into the .rec itself, so they survive a crash.",
      group="Capture", min=1, max=120, advanced=true },

    -- Instant Replay
    { key="IR_ENABLED",      type="bool",   default=false, label="Instant Replay",
      desc="Continuously buffer recent data in memory. Press the Save Replay "
        .. "hotkey (or the button) to dump the last N seconds to disk.",
      group="Instant Replay" },
    { key="IR_BUFFER_SEC",   type="number", default=30,   label="Buffer Length (s)",
      desc="How many seconds to keep in the rolling buffer.",      group="Instant Replay",
      min=5,   max=600, int=true },

    -- Indicator overlay (small dot in a screen corner while capturing)
    { key="INDICATOR_ENABLED", type="bool",   default=true, label="Show indicator",
      desc="A small dot in a screen corner — red while recording, white while "
        .. "Instant Replay is buffering. Sits at low opacity to stay out of the way.",
      group="Indicator" },
    { key="INDICATOR_CORNER",  type="choice", default="TopRight", label="Corner",
      desc="Which corner of the screen the indicator appears in.",
      group="Indicator",
      choices={ "TopLeft", "TopRight", "BottomLeft", "BottomRight" } },

    -- Hotkeys — Open UI first because it's the entry point the user reaches
    -- for most often (especially on first use). Record Toggle and Save
    -- Instant Replay follow.
    { key="HOTKEY_UI",           type="key", default="RightShift",label="Open UI",
      desc="Shows / hides this window.",                          group="Hotkeys" },
    { key="HOTKEY_RECORD",       type="key", default="F8",        label="Record Toggle",
      desc="Starts / stops a full recording.",                    group="Hotkeys" },
    { key="HOTKEY_SAVE_REPLAY",  type="key", default="F7",        label="Save Instant Replay",
      desc="Dumps the rolling buffer (when Instant Replay is on).",group="Hotkeys" },

    -- Sources (managed via the Sources tab, not the Settings tab)
    { key="SRC_PLAYER_PARTS", type="bool", default=true,  label="Player parts",
      desc="Per-tick world position + quaternion of every BasePart in each character.",
      group="Sources" },
    { key="INCLUDE_LOCAL",   type="bool", default=true,  label="Include yourself",
      desc="Record the local player (you). Off if you only want to capture other players.",
      group="Sources" },
    { key="SRC_CAMERA",       type="bool", default=false, label="Player camera",
      desc="Per-tick CFrame + FOV of the local camera. Imports as a Blender camera.",
      group="Sources" },
    { key="CAPTURE_VIEWMODEL", type="bool", default=true,  label="POV viewmodel",
      desc="First-person hands + gun rig for FPS games. Auto-detected; "
        .. "imports as a separate Viewmodel collection.",
      group="Sources" },
    { key="SRC_SUBJECTS",     type="bool", default=true,  label="World subjects",
      desc="Record NPC rigs, vehicles and (optionally) moving assemblies "
        .. "found by walking the world, within CAPTURE_RADIUS. Until 2.2.0 the "
        .. "recorder's ONLY entity sources were Players:GetPlayers() and one "
        .. "viewmodel, so an NPC or a vehicle was structurally invisible and "
        .. "every scale number this project has was a players-only lower bound.",
      group="Sources" },
    -- [2.5.0/JOINTS]  PER-JOINT POSE CAPTURE.  DEFAULT OFF, and the default is
    -- the honest one: turning this on changes the FORMAT STRING to ROCORDER/5
    -- and adds a required feature, so every /4 reader refuses the file. It is
    -- opt-in until the importer reads it.
    --
    -- THE PRICE, MEASURED, not estimated — evidence/replay/recorder_v2/
    -- price_joints.py 1.1.1 on the repaired first live /4 recording
    -- (11,838,053 B, 1,628 frames, 93.9% of its pose bytes belonging to rigs,
    -- i.e. the WORST CASE for this feature):
    --     a part column costs a mean 60.344 B over 184,198 emitted columns
    --     a joint column costs a mean 50.219 B  (0.832x — joint transforms are
    --       LOCAL offsets, part poses are WORLD positions at ~7,000 studs, and
    --       the encoder is %.3f/%.5f TEXT, so digit count IS byte count)
    --     109,850 joint-frames where both endpoint slots are present
    --     -> +47.5% of the file with no elision, +32.2% at the rig elision
    --        rate this file actually shows (32.154%)
    -- On a world-heavy recording the surcharge is far smaller, because it
    -- lands only on entities that HAVE a joint graph.
    { key="CAPTURE_JOINTS",   type="bool", default=false, label="Joint rotations",
      desc="Record each Motor6D's Transform every tick, alongside the part "
        .. "poses. Needed for keyframe animation editing and for the "
        .. "Motor6D.Transform playback path (11.09x cheaper than C0). "
        .. "MAKES THE FILE ROCORDER/5 — a /4 reader will refuse it. "
        .. "Costs +32% to +48% of the stream on an all-rig recording.",
      group="Sources" },

    -- ------------------------------------------------------------------
    -- [2.5.2/DEBUGVIEW]  THE LIVE IN-WORLD CAPTURE VIEW.
    --
    -- DEFAULT OFF, and the default is the honest one for a reason stronger
    -- than tidiness: this is a debug view for a PERFORMANCE investigation,
    -- and a debug view that costs frame rate poisons the thing it is
    -- measuring. The user is chasing a quarter-second discovery stall at
    -- 30 Hz; an overlay that quietly added a millisecond a frame would move
    -- the number being investigated.
    --
    -- The three knobs are the three ways it can cost anything:
    --   DEBUG_VIEW      off = two table reads and a branch per Heartbeat.
    --   DEBUG_VIEW_MAX  how many labels may exist AT ALL. Pooled, so this is
    --                   also the total instance budget; nothing is ever
    --                   rebuilt, only re-pointed and re-labelled.
    --   DEBUG_VIEW_HZ   the label refresh rate, DECOUPLED from TICK_RATE.
    --                   A human cannot read a number that changes 30 times a
    --                   second, so refreshing at capture rate would buy
    --                   nothing and cost 6x.
    -- ------------------------------------------------------------------
    { key="DEBUG_VIEW",     type="bool",   default=false,
      label="Live 3D capture view",
      desc="Draw a label over every tracked subject showing what it is, its "
        .. "uid, its distance from the capture origin, its slot count and its "
        .. "scope state, COLOUR-CODED by which radius band it is in. Reads "
        .. "the Tracker's own state -- it never re-measures distance or "
        .. "re-evaluates the radius rule, so it cannot disagree with the "
        .. "recording. Costs nothing while off.",
      group="Debug" },
    { key="DEBUG_VIEW_MAX", type="number", default=24,
      label="Max labels drawn",
      desc="Cap on how many labels may be drawn. The NEAREST win, same order "
        .. "the subject cap itself cuts on, and the on-screen banner always "
        .. "states drawn-vs-tracked so a cap is never a silent truncation.",
      group="Debug", min=1, max=128, int=true },
    { key="DEBUG_VIEW_HZ",  type="number", default=5,
      label="Label refresh (Hz)",
      desc="How often the labels are re-evaluated, independent of Tick Rate. "
        .. "Text is written only when a value CHANGES, so an idle subject "
        .. "costs comparisons and no property writes at all.",
      group="Debug", min=1, max=60, int=true },
}

-- Groups that do NOT belong on the Settings tab (managed elsewhere).
local SETTINGS_TAB_OMIT = { Sources = true }

local SETTINGS_PATH = FOLDER .. "/settings.json"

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
-- Encoding helpers
----------------------------------------------------------------
-- ROCORDER/4 added "~" and "*" to the frame grammar, so they join the set of
-- characters a captured name may never contain. Names are display-only under
-- /4 (identity is (uid, rev, slot)), but keeping them separator-free costs
-- nothing and keeps the debug log parseable.
local function sanitizeName(s)
    return (s:gsub("[;:=,|~*]", "_"))
end

-- MarketplaceService:GetProductInfo yields and makes an HTTP call. Cache the
-- result so we don't refetch on every recording, replay save, or Files refresh.
-- Place-info cache (1.24.2). One MarketplaceService:GetProductInfo call per
-- placeId yields both the Name (for filename slug + Files-tab display) and
-- the IconImageAssetId (for the game thumbnail next to the recording row).
-- `false` marks a hard failure so we don't retry forever.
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

local function matrixToQuat(m00,m01,m02,m10,m11,m12,m20,m21,m22)
    local trace = m00 + m11 + m22
    local qw,qx,qy,qz
    if trace > 0 then
        local s = math.sqrt(trace + 1.0) * 2.0
        qw = 0.25*s; qx = (m21-m12)/s; qy = (m02-m20)/s; qz = (m10-m01)/s
    elseif m00 > m11 and m00 > m22 then
        local s = math.sqrt(1.0 + m00 - m11 - m22) * 2.0
        qw = (m21-m12)/s; qx = 0.25*s; qy = (m01+m10)/s; qz = (m02+m20)/s
    elseif m11 > m22 then
        local s = math.sqrt(1.0 + m11 - m00 - m22) * 2.0
        qw = (m02-m20)/s; qx = (m01+m10)/s; qy = 0.25*s; qz = (m12+m21)/s
    else
        local s = math.sqrt(1.0 + m22 - m00 - m11) * 2.0
        qw = (m10-m01)/s; qx = (m02+m20)/s; qy = (m12+m21)/s; qz = 0.25*s
    end
    return qx,qy,qz,qw
end

----------------------------------------------------------------
-- ROCORDER/4 bit packing.
--
-- A frame's per-entity presence and unchanged flags are carried as UNPADDED
-- base64url over ceil(nSlots/8) bytes, LSB first within each byte:
--     slot i (1-based) -> byte floor((i-1)/8), bit ((i-1)%8)
-- base64url ("-" and "_" instead of "+" and "/") is chosen so the alphabet
-- cannot collide with any of the frame separators ";", ":", "|", "~", "*", ",".
-- Unpadded so "=" never appears either.
--
-- Cost, MEASURED on the 863.8 MB Rivals session (measure/v2_price.py):
--   this scheme                +0.364 B/part/frame   (+0.60% of the file)
--   an explicit "<slot>=" id column on every column
--                              +2.618 B/part/frame   (+4.34%)  -> 7.19x worse
-- and it is only carried on the ~27-slot CURRENT revision, not on the union of
-- every slot the uid ever had: 11,444 revision-slots / 422 revisions = 27.1
-- slots per revision against 11,444 / 66 = 173.4 per player, i.e. a per-player
-- slot table would need a 22-byte bitmap where a per-revision one needs 4.
----------------------------------------------------------------
local B64URL = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
local B64CHR = {}
for i = 1, 64 do B64CHR[i - 1] = string.sub(B64URL, i, i) end

-- flags: 1-based boolean array; n: how many slots are declared.
-- Returns "" for n <= 0.
local function packBits(flags, n)
    if n <= 0 then return "" end
    local nbytes = math.ceil(n / 8)
    local bytes = table.create and table.create(nbytes) or {}
    for b = 1, nbytes do
        local v = 0
        local base = (b - 1) * 8
        for j = 0, 7 do
            local idx = base + j + 1
            if idx <= n and flags[idx] then v = v + bit32.lshift(1, j) end
        end
        bytes[b] = v
    end
    local out = table.create and table.create(math.ceil(nbytes / 3) * 4) or {}
    local o = 0
    local i = 1
    while i <= nbytes do
        local b1 = bytes[i]
        local b2 = bytes[i + 1]
        local b3 = bytes[i + 2]
        o += 1; out[o] = B64CHR[bit32.rshift(b1, 2)]
        o += 1; out[o] = B64CHR[bit32.band(bit32.lshift(b1, 4), 63)
                                + (b2 and bit32.rshift(b2, 4) or 0)]
        if b2 then
            o += 1; out[o] = B64CHR[bit32.band(bit32.lshift(b2, 2), 63)
                                    + (b3 and bit32.rshift(b3, 6) or 0)]
            if b3 then
                o += 1; out[o] = B64CHR[bit32.band(b3, 63)]
            end
        end
        i += 3
    end
    return table.concat(out)
end

-- Camera source: encodes workspace.CurrentCamera as a single 'cam:' chunk
-- appended to a frame line. Backward compatible — old importers (and the
-- 1.0 importer) skip unknown chunks silently.
local function captureCameraStr(encode, posPrec)
    local cam = workspace.CurrentCamera
    if not cam then return nil end
    local cfStr = encode(cam.CFrame)
    return fmt("cam:%s,%." .. posPrec .. "f", cfStr, cam.FieldOfView)
end

----------------------------------------------------------------
-- Asset extractor — pull mesh/image bytes from the engine's loaded copy
-- (EditableMesh / EditableImage) instead of asking the CDN. This works for
-- any asset currently rendering in-game, including UGC the CDN refuses.
----------------------------------------------------------------
local EXTRACT_OK = typeof(AssetService.CreateEditableMeshAsync) == "function"
              and typeof(AssetService.CreateEditableImageAsync) == "function"

-- Asset IDs we've already attempted to extract this session (success or fail).
-- Persisted in _G so it survives reloads.
_G.ROCORDER_EXTRACTED = _G.ROCORDER_EXTRACTED or {}
local EXTRACTED = _G.ROCORDER_EXTRACTED

local function _assetIdFromRef(ref)
    if not ref then return nil end
    local s = tostring(ref)
    return s:match("(%d%d%d%d+)")
end

local function _geomPath(id) return ASSETS_FOLDER .. "/" .. id .. ".geom.json" end
local function _imgPath(id)  return ASSETS_FOLDER .. "/" .. id .. ".rgba"      end
local function _binPath(id)  return ASSETS_FOLDER .. "/" .. id              end

-- True if any form of this asset is already cached on disk OR has been
-- extracted during this session (the in-memory flag covers the brief race
-- where the queue worker has written the file but a downstream pass checks
-- before the filesystem cache catches up).
local function _isCached(id)
    if not id then return false end
    if EXTRACTED[id] then return true end
    if not isfile then return false end
    return isfile(_geomPath(id)) or isfile(_imgPath(id)) or isfile(_binPath(id))
end

-- Self-healing detection of stale pre-1.12 mesh geometry. Those files are
-- ROCORDER-GEOM/1 with all-zero UVs (the GetUV-on-vertex-id bug). The cached
-- file exists, so the extractor would normally skip re-extracting — leaving
-- the broken UVs forever. _geomStaleV1 reads the cached geom's header (once
-- per id per session, then remembered) and reports whether it's the broken
-- v1, so the enqueue path can delete + re-extract it as GEOM/2.
--
-- Uses _geomPath (the canonical path format delfile/isfile/readfile accept) —
-- the bulk listfiles-based migration couldn't reliably delete because
-- listfiles returns paths in a different format than delfile expects.
local _geomCheckedV2 = {}   -- id -> true once confirmed NOT stale (skip re-read)
local function _geomStaleV1(id)
    if not id or _geomCheckedV2[id] then return false end
    if not (isfile and readfile) then return false end
    local p = _geomPath(id)
    if not isfile(p) then return false end
    local ok, head = pcall(function() return readfile(p):sub(1, 48) end)
    if not ok or type(head) ~= "string" then return false end
    if head:find("ROCORDER-GEOM/1", 1, true) then
        return true   -- stale v1 — caller should delete + re-extract
    end
    _geomCheckedV2[id] = true   -- v2 (or non-v1) — don't read this file again
    return false
end

-- ============================================================================
-- Frame-rate-aware pacing for the extractor.
--
-- The earlier "yield every 500 verts / every entry" policy meant a single
-- ReadPixelsBuffer of a 1024x1024 texture (4 MB pulled atomically) or a 5000-
-- vertex mesh could chew ~50 ms in one go — visible as stutters even on a 144
-- fps client. We now:
--
--   1. Sample the actual frame delta via Heartbeat. A single global handler
--      under _G survives reloads (each load cleans up the previous one).
--   2. Before each chunk, ask paceExtractor() whether to yield. If the
--      previous frame was below ~45 fps, yield TWO frames to give the game
--      breathing room. Otherwise, take ~3 ms slices.
--
-- The trade-off: extraction takes longer in wall-clock (often 2-3x), but the
-- game doesn't stutter. Per user preference: smooth game > fast extraction.
-- ============================================================================
_G.ROCORDER_FRAME_DELTA = _G.ROCORDER_FRAME_DELTA or (1/60)
if _G.ROCORDER_FRAME_DELTA_HOOK then
    pcall(_G.ROCORDER_FRAME_DELTA_HOOK)
end
do
    local conn = RunService.Heartbeat:Connect(function(dt)
        _G.ROCORDER_FRAME_DELTA = dt
    end)
    _G.ROCORDER_FRAME_DELTA_HOOK = function()
        pcall(function() conn:Disconnect() end)
    end
end

-- ============================================================================
-- Actor-based extractor scaffolding.
--
-- The 1.9.15-1.9.17 saga proved a coroutine that desyncs isn't enough —
-- Roblox's editable APIs check whether the calling Script is parented to
-- an Actor specifically, not just whether the thread is desynchronized.
-- So we need a real Actor + Script setup. That requires writing to
-- `Script.Source`, which is normally read-only — but most executors
-- (including Xeno) patch that security check.
--
-- This block is a STAGED PROBE (1.9.18+): it only attempts to set up the
-- scaffold and verify communication round-trips. Actual extraction
-- offloading happens in a follow-up version once we confirm the probe
-- works. Probe steps:
--   1. Create Actor + worker LocalScript + two BindableEvents (job in,
--      result out) under it.
--   2. Try to write a known source to Script.Source.
--   3. Verify the write stuck by reading it back.
--   4. Parent the script to start it.
--   5. Send a "ping" job.
--   6. Wait up to 2 s for a "pong" response.
--   7. Print the result.
--
-- On any failure, the partial scaffold is destroyed and we fall back to
-- serial extraction. Sets _G.ROCORDER_ACTOR_OK = true iff the round-trip
-- worked.
-- ============================================================================
_G.ROCORDER_ACTOR_OK = false
_G.ROCORDER_ACTOR_ERR = nil
_G.ROCORDER_ACTOR_DETACH = _G.ROCORDER_ACTOR_DETACH or function() end

-- The Actor scaffold is CONFIRMED NON-FUNCTIONAL in Xeno: even a Script
-- with RunContext=Client, parented to PlayerScripts, never executes its
-- injected Source (it shows a red error in the dev console and never fires
-- Ready). Xeno doesn't run engine-created Script instances. So the actor
-- route to parallel extraction is a dead end here. We keep the code but
-- gate it off — and always clean up any actor a prior version created, so
-- the red console error goes away on next load.
local ENABLE_ACTOR_SCAFFOLD = false
do
    -- Clean up any actor from a prior script load (Xeno re-execute case),
    -- in both possible parents (workspace and PlayerScripts).
    pcall(_G.ROCORDER_ACTOR_DETACH)
    local function killStaleActor(parent)
        if not parent then return end
        local a = parent:FindFirstChild("_ROCORDER_ExtractorActor")
        if a then pcall(function() a:Destroy() end) end
    end
    killStaleActor(workspace)
    local _lp = Players and Players.LocalPlayer
    if _lp then killStaleActor(_lp:FindFirstChild("PlayerScripts")) end
end

if ENABLE_ACTOR_SCAFFOLD then
    -- Clean up any actor from a prior script load (Xeno re-execute case).
    pcall(_G.ROCORDER_ACTOR_DETACH)
    local stale = workspace:FindFirstChild("_ROCORDER_ExtractorActor")
    if stale then pcall(function() stale:Destroy() end) end

    local actor = Instance.new("Actor")
    actor.Name = "_ROCORDER_ExtractorActor"

    local jobEvent = Instance.new("BindableEvent")
    jobEvent.Name = "Job"
    jobEvent.Parent = actor

    local resultEvent = Instance.new("BindableEvent")
    resultEvent.Name = "Result"
    resultEvent.Parent = actor

    local readyEvent = Instance.new("BindableEvent")
    readyEvent.Name = "Ready"
    readyEvent.Parent = actor

    -- Choose a parent where script descendants will actually execute.
    -- LocalScript under workspace DOES NOT auto-run; it requires a player
    -- descendant ancestor (PlayerScripts, PlayerGui, Backpack, etc.) or a
    -- few other privileged services. Prefer Players.LocalPlayer.
    -- PlayerScripts if available; fall back to workspace (relies on the
    -- Script.RunContext path below).
    local actorParent = workspace
    local lp = Players and Players.LocalPlayer
    if lp then
        local ps = lp:FindFirstChildOfClass("PlayerScripts")
        if ps then actorParent = ps end
    end
    actor.Parent = actorParent

    -- Use `Script` with RunContext = Client rather than LocalScript. This
    -- is the modern API and runs regardless of parent (LocalScripts won't
    -- start under workspace). If Enum.RunContext doesn't exist on this
    -- Roblox build (pre-2023ish), the assignment silently falls through
    -- and we still have a regular Script — which only runs server-side
    -- in legacy mode but under a client executor often gets injected
    -- anyway.
    local workerScript = Instance.new("Script")
    workerScript.Name = "Worker"
    pcall(function()
        workerScript.RunContext = Enum.RunContext.Client
    end)

    -- Worker source. Inside an Actor's script, `task.desynchronize()` is
    -- a legitimate parallel context — and the editable APIs accept it.
    -- The worker:
    --   1. Signals "ready" on first run so the main thread knows the
    --      Source took.
    --   2. Listens for jobs on Job event.
    --   3. Handles ping (returns "pong" immediately) and extract jobs
    --      (does CreateEditable*Async + reads in desync, posts result).
    local workerSource = [==[
        local actor = script.Parent
        local jobEvent = actor:WaitForChild("Job")
        local resultEvent = actor:WaitForChild("Result")
        local readyEvent = actor:WaitForChild("Ready")
        local AssetService = game:GetService("AssetService")

        -- Signal ready BEFORE any heavy work so main thread knows the
        -- Source successfully ran. main thread waits up to 2 s for this.
        readyEvent:Fire("ready")

        jobEvent.Event:Connect(function(jobId, kind, payload)
            if kind == "ping" then
                resultEvent:Fire(jobId, true, "pong")
                return
            end

            if kind == "image" then
                local content = payload
                local ok, ei
                task.desynchronize()
                ok, ei = pcall(function()
                    return AssetService:CreateEditableImageAsync(content)
                end)
                if not ok or not ei then
                    task.synchronize()
                    resultEvent:Fire(jobId, false,
                        "CreateEditableImageAsync: " .. tostring(ei))
                    return
                end
                local sz = ei.Size
                local w = math.floor(sz.X); local h = math.floor(sz.Y)
                if w <= 0 or h <= 0 then
                    task.synchronize()
                    resultEvent:Fire(jobId, false, "zero-size image")
                    return
                end
                local buf
                local okBuf = pcall(function()
                    buf = ei:ReadPixelsBuffer(Vector2.new(0, 0), sz)
                end)
                task.synchronize()
                if not okBuf or not buf then
                    resultEvent:Fire(jobId, false, "ReadPixelsBuffer failed")
                    return
                end
                local data
                pcall(function() data = buffer.tostring(buf) end)
                if not data then
                    resultEvent:Fire(jobId, false, "buffer.tostring failed")
                    return
                end
                resultEvent:Fire(jobId, true,
                    string.format("ROCORDER-RGBA8\n%d\n%d\n", w, h) .. data)
                return
            end

            if kind == "mesh" then
                local content = payload
                local ok, em
                task.desynchronize()
                ok, em = pcall(function()
                    return AssetService:CreateEditableMeshAsync(content)
                end)
                if not ok or not em then
                    task.synchronize()
                    resultEvent:Fire(jobId, false,
                        "CreateEditableMeshAsync: " .. tostring(em))
                    return
                end
                local vids = em:GetVertices()
                if not vids or #vids == 0 then
                    task.synchronize()
                    resultEvent:Fire(jobId, false, "no vertices")
                    return
                end
                local verts, uvs, normals = {}, {}, {}
                local idMap = {}
                for i, vid in ipairs(vids) do
                    idMap[vid] = i - 1
                    local p = em:GetPosition(vid)
                    verts[#verts+1] = p.X; verts[#verts+1] = p.Y; verts[#verts+1] = p.Z
                    local okUV, uv = pcall(em.GetUV, em, vid)
                    if okUV and uv then
                        uvs[#uvs+1] = uv.X; uvs[#uvs+1] = uv.Y
                    else
                        uvs[#uvs+1] = 0; uvs[#uvs+1] = 0
                    end
                    local okN, n = pcall(em.GetNormal, em, vid)
                    if okN and n then
                        normals[#normals+1] = n.X; normals[#normals+1] = n.Y; normals[#normals+1] = n.Z
                    end
                    -- pace lightly inside actor too
                    if i % 500 == 0 then task.wait() end
                end
                local faces = {}
                local fids
                local okF = pcall(function() fids = em:GetFaces() end)
                if not okF or not fids then
                    okF = pcall(function() fids = em:GetTriangles() end)
                end
                if okF and fids then
                    for i, fid in ipairs(fids) do
                        local fv
                        local okFV = pcall(function() fv = em:GetFaceVertices(fid) end)
                        if not okFV or not fv then
                            okFV = pcall(function() fv = { em:GetTriangleVertices(fid) } end)
                        end
                        if okFV and fv and #fv >= 3 then
                            local a, b, c = idMap[fv[1]], idMap[fv[2]], idMap[fv[3]]
                            if a and b and c then
                                faces[#faces+1] = a; faces[#faces+1] = b; faces[#faces+1] = c
                            end
                        end
                        if i % 500 == 0 then task.wait() end
                    end
                end
                task.synchronize()
                if #faces == 0 then
                    resultEvent:Fire(jobId, false, "no faces produced")
                    return
                end
                -- Pass back a table. BindableEvents can carry tables across
                -- actor boundaries.
                resultEvent:Fire(jobId, true, {
                    format = "ROCORDER-GEOM/1",
                    verts = verts, uvs = uvs, normals = normals, faces = faces,
                })
                return
            end

            resultEvent:Fire(jobId, false, "unknown kind " .. tostring(kind))
        end)
    ]==]

    -- Try writing the Source. Most executors patch the security check
    -- that makes this read-only.
    local writeOk = pcall(function() workerScript.Source = workerSource end)
    local readBack
    pcall(function() readBack = workerScript.Source end)
    local stuck = writeOk and (readBack == workerSource)

    if not stuck then
        _G.ROCORDER_ACTOR_ERR =
            "Script.Source write " ..
            (writeOk and "appeared to succeed but didn't stick (" ..
                (readBack and (#readBack > 60 and (#readBack .. " bytes")
                    or readBack:sub(1, 60)) or "nil") .. ")"
                or "threw")
        pcall(function() workerScript:Destroy() end)
        pcall(function() actor:Destroy() end)
        print("[ROCORDER] Actor scaffold unavailable: "
            .. _G.ROCORDER_ACTOR_ERR)
    else
        -- Start the script. Listen for the "ready" signal.
        local ready = false
        local readyConn
        readyConn = readyEvent.Event:Connect(function() ready = true end)
        workerScript.Parent = actor

        local waited = 0
        while not ready and waited < 2.0 do
            task.wait(0.05); waited = waited + 0.05
        end
        if readyConn then readyConn:Disconnect() end

        if not ready then
            _G.ROCORDER_ACTOR_ERR = "Actor worker script never signaled ready "
                .. "(maybe Source.set silently failed, or scripts under "
                .. "Actors are disabled in this executor)"
            pcall(function() workerScript:Destroy() end)
            pcall(function() actor:Destroy() end)
            print("[ROCORDER] Actor scaffold unavailable: "
                .. _G.ROCORDER_ACTOR_ERR)
        else
            -- Round-trip ping test
            local pong = nil
            local pongConn
            pongConn = resultEvent.Event:Connect(function(jobId, ok, data)
                if jobId == "probe-ping" then
                    pong = { ok = ok, data = data }
                end
            end)
            jobEvent:Fire("probe-ping", "ping", nil)
            waited = 0
            while pong == nil and waited < 2.0 do
                task.wait(0.05); waited = waited + 0.05
            end
            if pongConn then pongConn:Disconnect() end

            if pong and pong.ok and pong.data == "pong" then
                _G.ROCORDER_ACTOR_OK = true
                _G.ROCORDER_ACTOR = actor
                _G.ROCORDER_ACTOR_JOB = jobEvent
                _G.ROCORDER_ACTOR_RESULT = resultEvent
                _G.ROCORDER_ACTOR_DETACH = function()
                    pcall(function() actor:Destroy() end)
                    _G.ROCORDER_ACTOR_OK = false
                    _G.ROCORDER_ACTOR = nil
                end
                print("[ROCORDER] Actor scaffold installed and ping round-trip "
                    .. "succeeded — parallel extraction available")
            else
                _G.ROCORDER_ACTOR_ERR = pong and ("ping returned " .. tostring(pong.data))
                    or "ping timed out (worker not responding to BindableEvents)"
                pcall(function() actor:Destroy() end)
                print("[ROCORDER] Actor scaffold unavailable: "
                    .. _G.ROCORDER_ACTOR_ERR)
            end
        end
    end
end

-- The naive "desync from main thread" probe (1.9.15-1.9.19) was
-- misleading: pcall(task.desynchronize) returns success even outside an
-- Actor, but the call effectively does nothing — Roblox just prints a
-- warning ("task.synchronize() should only be called from a script that
-- is a descendant of an Actor") and treats the thread as still
-- synchronized. So a "parallel Luau available" message would lie. The
-- ONLY meaningful parallel path on a client is the Actor scaffold above
-- (real Actor + LocalScript inside it). _G.ROCORDER_ACTOR_OK is the
-- single source of truth for "is parallel extraction actually running?".

-- ============================================================================
-- Actor job dispatch.
--
-- When the Actor scaffold passed its probe (_G.ROCORDER_ACTOR_OK = true),
-- mesh and image extraction can be offloaded into the actor's worker
-- script — which runs in parallel context and doesn't stall the main
-- thread on CreateEditable*Async or any of the editable read methods.
--
-- _runJobInActor sends a (kind, payload) job, waits for the matching
-- result event by job id, and returns the data — or nil + reason on
-- timeout / actor reporting failure. Caller decides whether to retry
-- in serial.
-- ============================================================================
local _actorJobCounter = 0
local function _runJobInActor(kind, payload, timeoutSec)
    if not _G.ROCORDER_ACTOR_OK then return nil, "actor unavailable" end
    if not _G.ROCORDER_ACTOR_JOB or not _G.ROCORDER_ACTOR_RESULT then
        return nil, "actor events missing"
    end
    _actorJobCounter = _actorJobCounter + 1
    local jobId = "j" .. _actorJobCounter

    local result
    local conn
    conn = _G.ROCORDER_ACTOR_RESULT.Event:Connect(function(rJobId, ok, data)
        if rJobId == jobId then result = { ok = ok, data = data } end
    end)

    pcall(function() _G.ROCORDER_ACTOR_JOB:Fire(jobId, kind, payload) end)

    local waited = 0
    local timeout = timeoutSec or 30
    while result == nil and waited < timeout do
        task.wait(0.05); waited = waited + 0.05
    end
    if conn then pcall(function() conn:Disconnect() end) end

    if not result then return nil, "actor job timed out after " .. timeout .. "s" end
    if not result.ok then return nil, tostring(result.data or "actor reported failure") end
    return result.data
end

local EXTRACT_SLICE_SEC = 0.003   -- ~3 ms of work per frame, max
local EXTRACT_BACKOFF_FPS = 45    -- below this, back off harder
local _lastPaceYieldAt = 0
local function paceExtractor()
    local now = os.clock()
    if _G.ROCORDER_FRAME_DELTA > (1 / EXTRACT_BACKOFF_FPS) then
        -- Game is below our floor — yield two frames so we don't pile on.
        task.wait()
        task.wait()
        _lastPaceYieldAt = os.clock()
        return
    end
    local elapsed = now - _lastPaceYieldAt
    if elapsed > 0.030 then
        -- A single chunk took >30 ms. We almost certainly just returned
        -- from a heavy Roblox API call we couldn't pace inside
        -- (CreateEditableMeshAsync / CreateEditableImageAsync / a big
        -- ReadPixelsBuffer / a synchronous JSONEncode of a remaining
        -- string-concat tail). Yield THREE frames so the game can render
        -- a clean frame before the next chunk starts — single-frame yields
        -- leave the game ~7 ms (at 144 fps) to recover, which is rarely
        -- enough after a 100-150 ms hitch.
        task.wait()
        task.wait()
        task.wait()
        _lastPaceYieldAt = os.clock()
    elseif elapsed > EXTRACT_SLICE_SEC then
        task.wait()
        _lastPaceYieldAt = os.clock()
    end
end

-- Roblox sometimes hands us a Content userdata and sometimes a URL string.
-- Normalize to whatever CreateEditable*Async accepts on this client version.
local function _toContent(ref)
    if typeof(ref) == "Content" then return ref end
    if type(ref) == "string" then
        if typeof(Content) == "table" or typeof(Content) == "userdata" then
            -- Modern API: Content.fromUri(<rbxassetid://N>)
            local ok, c = pcall(function() return Content.fromUri(ref) end)
            if ok and c then return c end
        end
        return ref  -- last resort: pass the URL through
    end
    return ref
end

-- Extract mesh geometry from a BasePart that has a mesh (MeshPart or a Part
-- with a SpecialMesh child). Returns a JSON-encodable table:
--   { verts = {x,y,z, ...}, uvs = {u,v, ...},
--     normals = {x,y,z, ...}, faces = {a,b,c, ...} }   (0-indexed)
-- Or returns nil + reason string.
local geomFromEditable   -- fwd decl — defined right after extractMeshFromPart
local function extractMeshFromPart(part, partInfoRef)
    if not EXTRACT_OK then return nil, "EditableMesh API unavailable" end
    local content
    if part and part:IsA("MeshPart") then
        local ok, mc = pcall(function() return part.MeshContent end)
        if ok and mc then content = mc end
        if not content then
            local ok2, mid = pcall(function() return part.MeshId end)
            if ok2 and mid and mid ~= "" then content = _toContent(mid) end
        end
    elseif part then
        local sm = part:FindFirstChildOfClass("SpecialMesh")
        if sm then
            local ok, mid = pcall(function() return sm.MeshId end)
            if ok and mid and mid ~= "" then content = _toContent(mid) end
        end
    end
    -- Fallback: extract by a content URL from partInfo. Used for
    -- CharacterMesh overrides where the part itself has no mesh — the
    -- mesh content lives on a separate CharacterMesh instance and we
    -- recorded its asset URL on the part record.
    if not content and partInfoRef and partInfoRef.meshId then
        content = _toContent(partInfoRef.meshId)
    end
    if not content then return nil, "no mesh content on part" end

    -- FAST PATH: dispatch to the Actor's worker if available. Everything
    -- inside the actor runs in parallel context, so CreateEditableMeshAsync
    -- + GetVertices + per-vert loop + GetFaces loop don't stall the main
    -- thread. We get back a ready-built geom table. Falls through to
    -- serial path on any actor error so a single bad job doesn't break the
    -- recorder.
    if _G.ROCORDER_ACTOR_OK then
        local geom, err = _runJobInActor("mesh", content)
        if geom then return geom end
        -- err is informational; fall through to serial below.
    end

    local okem, em = pcall(function()
        return AssetService:CreateEditableMeshAsync(content)
    end)
    if not okem or not em then return nil, "CreateEditableMeshAsync: " .. tostring(em) end
    return geomFromEditable(em)
end

-- Walk an EditableMesh into a GEOM/2 table (verts + faces + per-corner UVs).
-- Shared by extractMeshFromPart (reference meshes) and the WrapDeformer path
-- (engine-deformed layered garments). Forward-declared above extractMeshFromPart.
geomFromEditable = function(em)
    -- One-time API capability probe: tells us EXACTLY which UV accessors this
    -- Roblox build exposes, so if UVs still come out flat we know whether
    -- GetFaceUVs is even available (vs needing a different method).
    if not _G.ROCORDER_UV_PROBE_LOGGED then
        _G.ROCORDER_UV_PROBE_LOGGED = true
        local function has(m) return (typeof(em[m]) == "function") and "yes" or "no" end
        local msg = fmt("EditableMesh API probe: GetFaceUVs=%s GetUVs=%s "
            .. "GetUV=%s GetFaceVertices=%s GetFaceNormals=%s",
            has("GetFaceUVs"), has("GetUVs"), has("GetUV"),
            has("GetFaceVertices"), has("GetFaceNormals"))
        print("[ROCORDER] " .. msg)
        if _G.ROCORDER_CURRENT_DBG then pcall(_G.ROCORDER_CURRENT_DBG, "  " .. msg) end
    end

    local vids = em:GetVertices()
    if not vids or #vids == 0 then return nil, "no vertices" end
    local verts = {}
    local idMap = {}    -- engine-vertex-id -> 0-indexed slot
    -- Positions only here. UVs are read PER FACE CORNER below — in the stable
    -- EditableMesh API, GetUV(id) takes a *UV id*, not a vertex id (the old
    -- code passed a vertex id, so every UV came back as the 0,0 fallback and
    -- textures rendered as a single flat color). UV ids live per-face via
    -- GetFaceUVs(faceId).
    for i, vid in ipairs(vids) do
        idMap[vid] = i - 1
        local p = em:GetPosition(vid)
        verts[#verts+1] = p.X; verts[#verts+1] = p.Y; verts[#verts+1] = p.Z
        paceExtractor()
    end

    -- Faces + per-corner UVs (GEOM/2). Method names vary by API revision, so
    -- everything is pcall-probed and degrades to geometry-only (UV 0,0) if the
    -- face-UV accessors are missing.
    local faces, faceUVs = {}, {}
    local uvCache = {}   -- uvId -> {x,y}  (GetUV can repeat across corners)
    local function uvFor(uvid)
        if uvid == nil then return 0, 0 end
        local c = uvCache[uvid]
        if c then return c[1], c[2] end
        local okU, uv = pcall(em.GetUV, em, uvid)
        if okU and uv then
            uvCache[uvid] = { uv.X, uv.Y }
            return uv.X, uv.Y
        end
        uvCache[uvid] = { 0, 0 }
        return 0, 0
    end

    local fids
    local okF = pcall(function() fids = em:GetFaces() end)
    if not okF or not fids then
        okF = pcall(function() fids = em:GetTriangles() end)
    end
    if okF and fids then
        for i, fid in ipairs(fids) do
            local fv
            local okFV = pcall(function() fv = em:GetFaceVertices(fid) end)
            if not okFV or not fv then
                okFV = pcall(function() fv = { em:GetTriangleVertices(fid) } end)
            end
            if okFV and fv and #fv >= 3 then
                local a, b, c = idMap[fv[1]], idMap[fv[2]], idMap[fv[3]]
                if a and b and c then
                    faces[#faces+1] = a; faces[#faces+1] = b; faces[#faces+1] = c
                    -- per-corner UV ids for this face, corner-aligned with fv
                    local fuv
                    pcall(function() fuv = em:GetFaceUVs(fid) end)
                    for k = 1, 3 do
                        local u, v = uvFor(fuv and fuv[k])
                        faceUVs[#faceUVs+1] = u; faceUVs[#faceUVs+1] = v
                    end
                end
            end
            paceExtractor()
        end
    end
    if #faces == 0 then return nil, "no faces produced" end

    -- UV sanity log: proves whether UV extraction actually worked. Flat
    -- [0..0] means GetFaceUVs/GetUV returned nothing on this build.
    if _G.ROCORDER_CURRENT_DBG and #faceUVs > 0 then
        local mn, mx = math.huge, -math.huge
        for i = 1, #faceUVs do
            local v = faceUVs[i]
            if v < mn then mn = v end
            if v > mx then mx = v end
        end
        pcall(_G.ROCORDER_CURRENT_DBG, fmt(
            "  geom: %d verts, %d tris, UV range [%.3f..%.3f]%s",
            #verts / 3, #faces / 3, mn, mx,
            (mx <= mn + 1e-6) and "  *** UVs FLAT — extraction failed" or ""))
    end

    return {
        format = "ROCORDER-GEOM/2",
        verts = verts, faces = faces, faceUVs = faceUVs,
    }
end

-- Encode a geom table to JSON with pacing between sections. A single
-- HttpService:JSONEncode on a 500 KB mesh blob blocks for 50-100 ms — long
-- enough to be a frame-killer on its own. We split the encode into four
-- subarray encodes (verts / uvs / normals / faces) with paceExtractor()
-- between them, so the work spreads across 2-4 frames instead of all
-- happening in one.
-- Manually encode a flat numeric array as JSON, pacing every CHUNK
-- elements. HttpService:JSONEncode of a 30000-number array (10k-vert mesh's
-- verts) blocks for ~20-40 ms in unbreakable C code; pacing AROUND that
-- can't help. Doing tostring() in a Lua loop with periodic paceExtractor()
-- yields lets us cut each encode into ~1 ms slices. tostring on a float
-- produces JSON-valid number literals (digits, optional ., optional e exp).
local _NUMARRAY_PACE_EVERY = 1000
local function _encodeNumberArrayPaced(arr)
    if not arr then return "null" end
    local n = #arr
    if n == 0 then return "[]" end
    local pieces = table.create(n)
    for i = 1, n do
        pieces[i] = tostring(arr[i])
        if i % _NUMARRAY_PACE_EVERY == 0 then paceExtractor() end
    end
    return "[" .. table.concat(pieces, ",") .. "]"
end

local function _encodeGeomChunked(geom)
    if type(geom) ~= "table" then return nil, "geom not a table" end
    -- format string is a literal; arrays go through the paced encoder.
    -- GEOM/2 carries per-face-corner UVs (faceUVs, 6 floats/face) instead of
    -- the per-vertex uvs/normals of GEOM/1.
    paceExtractor()
    local body = table.concat({
        '{"format":"', geom.format or "ROCORDER-GEOM/2", '"',
        ',"verts":',   _encodeNumberArrayPaced(geom.verts),
        ',"faces":',   _encodeNumberArrayPaced(geom.faces),
        ',"faceUVs":', _encodeNumberArrayPaced(geom.faceUVs),
        '}',
    })
    paceExtractor()
    return body
end

-- Extract an image to raw RGBA8 bytes + a small text header. Filename ends in
-- .rgba so the importer reads it without sniffing. Returns header+bytes string
-- or nil + reason.
local function extractImageFromContent(ref)
    if not EXTRACT_OK then return nil, "EditableImage API unavailable" end
    local content = _toContent(ref)
    if not content then return nil, "no content" end

    -- FAST PATH: actor runs the whole image extraction in parallel and
    -- returns the final ROCORDER-RGBA8 string body. Skip the local strip
    -- loop entirely when this succeeds.
    if _G.ROCORDER_ACTOR_OK then
        local body, err = _runJobInActor("image", content)
        if type(body) == "string" then return body end
        -- fall through to serial extraction on actor failure
    end

    local ok, ei = pcall(function()
        return AssetService:CreateEditableImageAsync(content)
    end)
    if not ok or not ei then return nil, "CreateEditableImageAsync: " .. tostring(ei) end
    local sz = ei.Size
    local w, h = math.floor(sz.X), math.floor(sz.Y)
    if w <= 0 or h <= 0 then return nil, "zero-size image" end

    -- Read pixels in row-strips instead of one big atomic call. A 1024x1024
    -- RGBA8 image is 4 MB; pulling that in one ReadPixelsBuffer call stalls
    -- the frame for ~30-50 ms. Strips of ~64 KB pace the work across frames.
    local STRIP_BYTES = 65536
    local stripRows = math.max(4, math.min(h, math.floor(STRIP_BYTES / (w * 4))))
    local rowStride = w * 4
    local totalBytes = w * h * 4

    local accumulated
    local okBuf, errBuf = pcall(function()
        accumulated = buffer.create(totalBytes)
    end)
    if not okBuf or not accumulated then
        return nil, "buffer.create failed: " .. tostring(errBuf)
    end

    for y = 0, h - 1, stripRows do
        local sh = math.min(stripRows, h - y)
        local strip
        local okR, errR = pcall(function()
            strip = ei:ReadPixelsBuffer(Vector2.new(0, y), Vector2.new(w, sh))
        end)
        if not okR or not strip then
            return nil, fmt("ReadPixelsBuffer strip y=%d: %s", y, tostring(errR))
        end
        local okC = pcall(function()
            buffer.copy(accumulated, y * rowStride, strip, 0, sh * rowStride)
        end)
        if not okC then
            return nil, fmt("buffer.copy strip y=%d failed", y)
        end
        paceExtractor()
    end

    local data
    local okStr = pcall(function() data = buffer.tostring(accumulated) end)
    if not okStr or not data then return nil, "buffer.tostring failed" end
    if #data ~= totalBytes then
        return nil, fmt("size mismatch: got %d expected %d (w=%d h=%d)",
            #data, totalBytes, w, h)
    end
    -- Header: "ROCORDER-RGBA8\n<w>\n<h>\n" then raw RGBA bytes
    return fmt("ROCORDER-RGBA8\n%d\n%d\n", w, h) .. data
end

-- ===========================================================================
-- Stage 3a — record-time body-clothing composite.
--
-- Builds ONE per-avatar body texture in the R6 585x559 clothing-template
-- space: a skin base (from BodyColors) with the classic Shirt then Pants
-- alpha-composited on top, written as comp_<uid>.rgba. Block bodies (via the
-- importer's box->template UV map) and template-conformant CharacterMesh
-- bodies (via their authored UVs) sample it correctly, so we get
-- skin-through-transparent-clothing and proper shirt/pants layering (the
-- torso shows the pants waistband over the shirt) in a single texture.
--
-- Custom-UV / R15 bodies need the geometry reprojection (Stage 3b) and are
-- intentionally NOT pointed at this composite (see _applyBodyComposite's
-- rigType / R6-name gating). Fully pcall-defensive: any failure returns false
-- and the importer falls back to the per-part Stage 0 clothing path (which
-- also triggers when the comp_<uid>.rgba file is simply absent).
--
-- API call shapes confirmed by probe_composite.lua (composite/1):
--   AssetService:CreateEditableImage({ Size = Vector2 })
--   img:DrawRectangle(pos, size, Color3, transparency, ImageCombineType)
--   img:DrawImage(pos, srcImage, ImageCombineType)
-- ===========================================================================
local function _compositeBodyTexture(char, clothing, uid, dbg)
    if not EXTRACT_OK then return false end
    if not (clothing and (clothing.shirt or clothing.pants)) then return false end

    -- Canvas creation is pcall'd, so a build lacking CreateEditableImage just
    -- returns false here (no unguarded member access that could throw).
    local W, H = 585, 559
    local okCanvas, canvas = pcall(function()
        return AssetService:CreateEditableImage({ Size = Vector2.new(W, H) })
    end)
    if not okCanvas or not canvas then return false end

    -- Skin base from BodyColors (torso tone), default to a neutral skin.
    local skin = Color3.fromRGB(234, 184, 146)
    local bc = char and char:FindFirstChildOfClass("BodyColors")
    if bc then
        local okc, c = pcall(function() return bc.TorsoColor3 end)
        if okc and typeof(c) == "Color3" then skin = c end
    end
    local CT = Enum.ImageCombineType
    pcall(function()
        canvas:DrawRectangle(Vector2.new(0, 0), Vector2.new(W, H), skin, 0, CT.Overwrite)
    end)

    -- Shirt then Pants, both 585x559 in the same template layout. Pants drawn
    -- last so the waistband layers over the shirt on the torso overlap.
    local function drawGarment(ref)
        if not ref or ref == "" then return end
        local content = _toContent(ref)
        if not content then return end
        local okImg, img = pcall(function()
            return AssetService:CreateEditableImageAsync(content)
        end)
        if okImg and img then
            pcall(function() canvas:DrawImage(Vector2.new(0, 0), img, CT.AlphaBlend) end)
        end
        paceExtractor()
    end
    drawGarment(clothing.shirt)
    drawGarment(clothing.pants)

    local okBuf, buf = pcall(function()
        return canvas:ReadPixelsBuffer(Vector2.new(0, 0), Vector2.new(W, H))
    end)
    if not okBuf or not buf then return false end
    local data
    if not pcall(function() data = buffer.tostring(buf) end) or not data then return false end

    local body = fmt("ROCORDER-RGBA8\n%d\n%d\n", W, H) .. data
    local path = ASSETS_FOLDER .. "/comp_" .. tostring(uid) .. ".rgba"
    local okW = pcall(writefile, path, body)
    if okW and dbg then
        dbg(fmt("  COMPOSITE body texture comp_%s OK (%d bytes, skin %d,%d,%d)",
            tostring(uid), #body,
            math.floor(skin.R * 255), math.floor(skin.G * 255), math.floor(skin.B * 255)))
    elseif (not okW) and dbg then
        dbg(fmt("  COMPOSITE body texture comp_%s write FAILED", tostring(uid)))
    end
    return okW
end

-- ===========================================================================
-- Experimental "Decal route" for clothing templates and other assets whose
-- content-type causes CreateEditableImageAsync to reject the URL directly.
--
-- Theory: the engine already has the bytes in memory (the player is wearing
-- the shirt — it's rendered every frame). Roblox rejects clothing IDs
-- because the asset content-type is "ShirtTemplate", not "Image". But if we
-- wrap the URL in a live Decal Instance and call Content.fromObject(decal),
-- the resulting Content references the loaded bytes via the Instance, not
-- the URL — possibly bypassing the type check on subsequent calls.
--
-- Procedure:
--   1. Create a hidden anchored Part deep underground and parent a Decal
--      to it with Texture = ref.
--   2. ContentProvider:PreloadAsync the decal so the engine actually loads
--      the texture (rather than waiting for first render).
--   3. Content.fromObject(decal) -> Content userdata.
--   4. CreateEditableImageAsync(content) -> EditableImage on success.
--   5. Strip-extract pixels exactly like extractImageFromContent.
--   6. Destroy the host Part (cleans up Decal too).
--
-- Falls back silently on any error — the caller will then try the standard
-- HTTP route. Used as step 3 of _processOne's cascade for image entries
-- (after direct extract, before HTTP).
-- ===========================================================================
local _decalHostFolder
local function _ensureDecalHost()
    if _decalHostFolder and _decalHostFolder.Parent then return _decalHostFolder end
    -- Reuse a host from a prior script load (Xeno re-execute case) so we
    -- don't accumulate orphan folders in workspace across reloads.
    local existing = workspace:FindFirstChild("_ROCORDER_DecalHost")
    if existing then _decalHostFolder = existing; return existing end
    local folder = Instance.new("Folder")
    folder.Name = "_ROCORDER_DecalHost"
    folder.Parent = workspace
    _decalHostFolder = folder
    return folder
end

local function _extractImageViaDecal(ref, dbg)
    if not EXTRACT_OK then return nil, "EditableImage API unavailable" end
    if typeof(Content) ~= "table" and typeof(Content) ~= "userdata" then
        return nil, "Content global unavailable"
    end
    -- Content.fromObject may not exist on older Roblox versions.
    if not (Content.fromObject) then
        return nil, "Content.fromObject not available"
    end
    if type(ref) ~= "string" or ref == "" then
        return nil, "Decal route needs a URL ref"
    end

    local host = Instance.new("Part")
    host.Anchored = true
    host.CanCollide = false
    host.CanTouch = false
    host.CanQuery = false
    host.Transparency = 1
    host.Size = Vector3.new(1, 1, 1)
    host.Position = Vector3.new(0, -1e5, 0)
    host.Parent = _ensureDecalHost()

    local decal = Instance.new("Decal")
    local okSet = pcall(function() decal.Texture = ref end)
    if not okSet then
        host:Destroy()
        return nil, "could not set Decal.Texture"
    end
    decal.Parent = host

    -- Block until the engine has actually downloaded/decoded the texture.
    -- Time-bound this: PreloadAsync can yield indefinitely on a hung CDN.
    local preloadDone = false
    task.spawn(function()
        local ok = pcall(function()
            ContentProvider:PreloadAsync({decal})
        end)
        preloadDone = ok or "errored"
    end)
    local waited = 0
    while not preloadDone and waited < 5.0 do
        task.wait(0.1); waited = waited + 0.1
    end
    if not preloadDone then
        host:Destroy()
        return nil, "PreloadAsync timed out (>5 s)"
    end

    local okC, content = pcall(function() return Content.fromObject(decal) end)
    if not okC or not content then
        host:Destroy()
        return nil, "Content.fromObject failed: " .. tostring(content)
    end

    local okEI, ei = pcall(function()
        return AssetService:CreateEditableImageAsync(content)
    end)
    if not okEI or not ei then
        host:Destroy()
        return nil, "CreateEditableImageAsync via Decal: " .. tostring(ei)
    end

    local sz = ei.Size
    local w, h = math.floor(sz.X), math.floor(sz.Y)
    if w <= 0 or h <= 0 then host:Destroy(); return nil, "zero-size image" end

    -- Strip-extract loop (same shape as extractImageFromContent). Kept
    -- inline rather than refactored so this experimental path can be
    -- removed cleanly if it turns out not to work.
    local STRIP_BYTES = 65536
    local stripRows = math.max(4, math.min(h, math.floor(STRIP_BYTES / (w * 4))))
    local rowStride = w * 4
    local totalBytes = w * h * 4
    local accumulated
    local okBuf = pcall(function() accumulated = buffer.create(totalBytes) end)
    if not okBuf or not accumulated then
        host:Destroy(); return nil, "buffer.create failed"
    end
    for y = 0, h - 1, stripRows do
        local sh = math.min(stripRows, h - y)
        local strip
        local okR = pcall(function()
            strip = ei:ReadPixelsBuffer(Vector2.new(0, y), Vector2.new(w, sh))
        end)
        if not okR or not strip then
            host:Destroy()
            return nil, fmt("ReadPixelsBuffer strip y=%d failed", y)
        end
        pcall(function()
            buffer.copy(accumulated, y * rowStride, strip, 0, sh * rowStride)
        end)
        paceExtractor()
    end
    local data
    local okStr = pcall(function() data = buffer.tostring(accumulated) end)
    host:Destroy()
    if not okStr or not data then return nil, "buffer.tostring failed" end
    return fmt("ROCORDER-RGBA8\n%d\n%d\n", w, h) .. data
end

-- One-shot helper: try to extract `ref` as an image (texture / decal / clothing
-- template) and write to ROCORDER/assets/<id>.rgba. Returns true if the file
-- ended up on disk by any means.
local function _extractImageRef(ref, dbg)
    local id = _assetIdFromRef(ref)
    if not id then return false end
    if EXTRACTED[id] or _isCached(id) then return true end
    EXTRACTED[id] = true
    local body, err = extractImageFromContent(ref)
    if body then
        local ok = pcall(writefile, _imgPath(id), body)
        if ok and dbg then
            dbg(fmt("  EXTRACT image %s OK (%d bytes)", id, #body))
        end
        return ok
    elseif dbg then
        dbg(fmt("  EXTRACT image %s FAILED: %s", id, tostring(err)))
    end
    return false
end

-- Walk every asset reference on a part and try to extract via the in-engine
-- API. Each successful extraction writes a single file in ROCORDER/assets/.
-- Skips assets already cached (any format). dbg() is optional and gets called
-- on success/failure for diagnostic logging.
local function extractPartAssets(part, partInfo, dbg)
    if not isfolder(ASSETS_FOLDER) then pcall(makefolder, ASSETS_FOLDER) end

    -- Mesh
    local meshId = _assetIdFromRef(partInfo.meshId)
    if meshId and not EXTRACTED[meshId] and not _isCached(meshId) then
        EXTRACTED[meshId] = true
        local geom, err = extractMeshFromPart(part)
        if geom then
            local ok = pcall(writefile, _geomPath(meshId), HttpService:JSONEncode(geom))
            if ok and dbg then
                dbg(fmt("  EXTRACT mesh %s OK (%d verts, %d faces)",
                    meshId, #geom.verts / 3, #geom.faces / 3))
            end
        elseif dbg then
            dbg(fmt("  EXTRACT mesh %s FAILED: %s", meshId, tostring(err)))
        end
        task.wait()
    end

    -- Image references on the part: textureId, colorMap, decals[]
    if partInfo.textureId then
        _extractImageRef(partInfo.textureId, dbg); task.wait()
    end
    if partInfo.colorMap then
        _extractImageRef(partInfo.colorMap, dbg); task.wait()
    end
    if partInfo.decals then
        for _, d in ipairs(partInfo.decals) do
            if d.texture then _extractImageRef(d.texture, dbg); task.wait() end
        end
    end
end

-- Extract a player's clothing textures (Shirt.ShirtTemplate, Pants.PantsTemplate,
-- ShirtGraphic.Graphic). These live on the Shirt/Pants instances, not on parts.
-- (Used as a fallback when not using the queue.)
local function extractClothingAssets(clothing, dbg)
    if not clothing then return end
    if clothing.shirt  then _extractImageRef(clothing.shirt, dbg);  task.wait() end
    if clothing.pants  then _extractImageRef(clothing.pants, dbg);  task.wait() end
    if clothing.tshirt then _extractImageRef(clothing.tshirt, dbg); task.wait() end
end

----------------------------------------------------------------
-- Layered clothing: ENGINE-DEFORMED garment capture (WrapDeformer).
--
-- The engine wraps layered garments onto the body on the GPU; the raw asset is
-- only the reference (undeformed) mesh. WrapDeformer:CreateEditableMeshAsync()
-- returns "an EditableMesh corresponding to the deformed parent mesh geometry"
-- — Roblox's OWN wrap result, exact, same topology as the reference (so the
-- garment's authored UVs/textures still apply). Probe-verified working from
-- the executor.
--
-- For each layered garment on a character we clone the whole character
-- (hidden, anchored, scripts stripped, parked far below the map), attach a
-- WrapDeformer with the garment's reference cage (the WrapLayer's inputs),
-- give the engine a beat, read the deformed mesh, and save it as
-- deformed_<uid>_<partName>.geom.json. The rig entry gets
-- `deformedGeom = "<that name>"` so the importer places the REAL geometry
-- and skips wrap reconstruction entirely. Runs async; never touches the live
-- character.
----------------------------------------------------------------
-- Per-vertex UV map of an EditableMesh: vid -> {u, v} (first face corner seen).
local function _vertexUVs(em)
    local uv = {}
    local uvCache = {}
    local function uvFor(uvid)
        if uvid == nil then return nil end
        local c = uvCache[uvid]
        if c then return c end
        local okU, val = pcall(em.GetUV, em, uvid)
        if okU and val then uvCache[uvid] = { val.X, val.Y }; return uvCache[uvid] end
        return nil
    end
    local fids
    if not pcall(function() fids = em:GetFaces() end) or not fids then return uv end
    for i, fid in ipairs(fids) do
        local fv, fuv
        pcall(function() fv = em:GetFaceVertices(fid) end)
        pcall(function() fuv = em:GetFaceUVs(fid) end)
        if fv and fuv then
            for k = 1, math.min(#fv, #fuv) do
                if uv[fv[k]] == nil then uv[fv[k]] = uvFor(fuv[k]) end
            end
        end
        if i % 400 == 0 then paceExtractor() end
    end
    return uv
end

local function captureDeformedGarments(player, char, rig, refs, dbg)
    if not EXTRACT_OK or not char then return end
    local garments = {}
    for _, p in ipairs(rig.parts) do
        if p.layered and p.referenceMeshId then garments[#garments + 1] = p end
    end
    if #garments == 0 then return end
    local okNew, testWd = pcall(Instance.new, "WrapDeformer")
    if not okNew or not testWd then
        if dbg then dbg("  DEFORM: WrapDeformer unavailable on this client") end
        return
    end
    testWd:Destroy()

    _G.ROCORDER_DEFORM_PENDING = (_G.ROCORDER_DEFORM_PENDING or 0) + 1
    task.spawn(function()
        local okTask, errTask = pcall(function()
        -- Structural readiness (NOT a motion wait): ensure can fire before the
        -- character's Motor6Ds finish assembling, which is how rigs got
        -- recorded with joints=0 and animation-contaminated rest poses. Poll
        -- for the RIG STRUCTURE briefly, then late-fill rig.joints so the
        -- true rest pose is computable analytically from C0/C1.
        local jdeadline = os.clock() + 2.5
        while os.clock() < jdeadline do
            if char:FindFirstChildWhichIsA("Motor6D", true) then break end
            task.wait(0.1)
        end
        if #rig.joints == 0 then
            for _, dsc in ipairs(char:GetDescendants()) do
                if dsc:IsA("Motor6D") and dsc.Part0 and dsc.Part1 then
                    rig.joints[#rig.joints + 1] = {
                        name  = dsc.Name,
                        part0 = dsc.Part0.Name,
                        part1 = dsc.Part1.Name,
                        c0    = { dsc.C0:GetComponents() },
                        c1    = { dsc.C1:GetComponents() },
                    }
                end
            end
            if dbg then
                dbg(fmt("  DEFORM: late joint scan -> %d Motor6Ds", #rig.joints))
            end
        end
        if #rig.joints == 0 then
            -- Jointless rig (custom animation system, e.g. CAC): derive the
            -- joints from the body parts' RigAttachments — the authored data
            -- Motor6Ds are BUILT from (C0/C1 are exactly the paired attachment
            -- CFrames). Ships with the mesh assets, scales with the avatar,
            -- present on any R15-family body regardless of how it's animated.
            local R15_PARENT = {
                LowerTorso = "HumanoidRootPart", UpperTorso = "LowerTorso",
                Head = "UpperTorso",
                LeftUpperArm = "UpperTorso", LeftLowerArm = "LeftUpperArm",
                LeftHand = "LeftLowerArm",
                RightUpperArm = "UpperTorso", RightLowerArm = "RightUpperArm",
                RightHand = "RightLowerArm",
                LeftUpperLeg = "LowerTorso", LeftLowerLeg = "LeftUpperLeg",
                LeftFoot = "LeftLowerLeg",
                RightUpperLeg = "LowerTorso", RightLowerLeg = "RightUpperLeg",
                RightFoot = "RightLowerLeg",
            }
            local byName = {}
            for _, d in ipairs(char:GetDescendants()) do
                if d:IsA("BasePart") and byName[d.Name] == nil then
                    byName[d.Name] = d
                end
            end
            for childName, parentName in pairs(R15_PARENT) do
                local cpart, ppart = byName[childName], byName[parentName]
                if cpart and ppart then
                    local c0att, c1att
                    for _, a in ipairs(ppart:GetChildren()) do
                        if a:IsA("Attachment") and a.Name:match("RigAttachment$") then
                            local b = cpart:FindFirstChild(a.Name)
                            if b and b:IsA("Attachment") then
                                c0att, c1att = a, b
                                break
                            end
                        end
                    end
                    if c0att and c1att then
                        rig.joints[#rig.joints + 1] = {
                            name  = childName,
                            part0 = parentName,
                            part1 = childName,
                            c0    = { c0att.CFrame:GetComponents() },
                            c1    = { c1att.CFrame:GetComponents() },
                        }
                    end
                end
            end
            if dbg then
                dbg(fmt("  DEFORM: joints derived from RigAttachments -> %d",
                    #rig.joints))
            end
        end

        -- Body source: a hidden clone of the LIVE character posed at the rig's
        -- restCFrames — the wrap target is then the SAME skeleton, proportions,
        -- and stance the importer displays, by construction. (A bind twin from
        -- the HumanoidDescription was tried and abandoned: description bodies
        -- have different bundle proportions than the in-game character —
        -- measured shoulders 3.00 vs 3.23, arms 1.40 vs 1.21 — so the engine
        -- fitted garments to a skeleton Blender never shows.)
        local okC, body = pcall(function()
            char.Archivable = true
            return char:Clone()
        end)
        if not okC or not body then
            if dbg then dbg("  DEFORM: character clone failed: " .. tostring(body)) end
            return
        end
        body.Name = "ROCORDER_deform_rig"
        pcall(function()
            for _, d in ipairs(body:GetDescendants()) do
                if d:IsA("BaseScript") or d:IsA("ModuleScript") or d:IsA("Sound") then
                    d:Destroy()
                elseif d:IsA("BasePart") then
                    d.Anchored = true
                    d.CanCollide = false
                    d.Transparency = 1
                end
            end
        end)
        body.Parent = workspace
        pcall(function()
            body:PivotTo(char:GetPivot() * CFrame.new(0, -1000, 0))
        end)
        -- Pose the clone at the TRUE rest pose, computed analytically from
        -- the Motor6D chain with Transform = identity: child = parent*C0*C1^-1.
        -- Exact, instant, independent of whatever animation was playing.
        -- Jointless rigs fall back to the rig restCFrames (posed snapshot).
        local cloneJoints = {}
        for _, d in ipairs(body:GetDescendants()) do
            if d:IsA("Motor6D") and d.Part0 and d.Part1 then
                cloneJoints[#cloneJoints + 1] = d
            end
        end
        if #cloneJoints > 0 then
            local done = {}
            local function poseFrom(part)
                for _, j in ipairs(cloneJoints) do
                    if j.Part0 == part and not done[j] then
                        done[j] = true
                        pcall(function()
                            j.Part1.CFrame = part.CFrame * j.C0 * j.C1:Inverse()
                        end)
                        poseFrom(j.Part1)
                    end
                end
            end
            local root = body:FindFirstChild("HumanoidRootPart", true)
                or cloneJoints[1].Part0
            poseFrom(root)
            if dbg then
                dbg(fmt("  DEFORM: clone posed analytically via %d Motor6Ds",
                    #cloneJoints))
            end
        elseif #rig.joints > 0 then
            -- No Motor6D instances but joints exist (derived from
            -- RigAttachments above, or late-filled): pose the clone
            -- analytically from rig.joints — same child = parent*C0*C1^-1 walk.
            local byName = {}
            for _, d in ipairs(body:GetDescendants()) do
                if d:IsA("BasePart") and byName[d.Name] == nil then
                    byName[d.Name] = d
                end
            end
            local jointsByParent = {}
            for _, j in ipairs(rig.joints) do
                jointsByParent[j.part0] = jointsByParent[j.part0] or {}
                table.insert(jointsByParent[j.part0], j)
            end
            local function poseFrom(name)
                local plist = jointsByParent[name]
                if not plist then return end
                local ppart = byName[name]
                if not ppart then return end
                for _, j in ipairs(plist) do
                    local cpart = byName[j.part1]
                    if cpart and j.c0 and #j.c0 >= 12 and j.c1 and #j.c1 >= 12 then
                        pcall(function()
                            cpart.CFrame = ppart.CFrame
                                * CFrame.new(unpack(j.c0))
                                * CFrame.new(unpack(j.c1)):Inverse()
                        end)
                        poseFrom(j.part1)
                    end
                end
            end
            poseFrom("HumanoidRootPart")
            if dbg then
                dbg(fmt("  DEFORM: clone posed analytically via %d rig joints",
                    #rig.joints))
            end
        else
            local rigByName = {}
            for _, p in ipairs(rig.parts) do rigByName[p.name] = p end
            local rootOff
            do
                local hrp = body:FindFirstChild("HumanoidRootPart", true)
                local e = hrp and rigByName[hrp.Name]
                if hrp and e and e.restCFrame and #e.restCFrame >= 12 then
                    rootOff = hrp.CFrame * CFrame.new(unpack(e.restCFrame)):Inverse()
                end
            end
            if rootOff then
                for _, d in ipairs(body:GetDescendants()) do
                    if d:IsA("BasePart") then
                        local e = rigByName[d.Name]
                        if e and e.restCFrame and #e.restCFrame >= 12 then
                            pcall(function()
                                d.CFrame = rootOff * CFrame.new(unpack(e.restCFrame))
                            end)
                        end
                    end
                end
            end
        end
        -- Emit the posed stance so the importer displays rest in this exact
        -- pose (first-wins on duplicate names; only body parts are consumed).
        rig.bindPose = {}
        for _, d in ipairs(body:GetDescendants()) do
            if d:IsA("BasePart") and rig.bindPose[d.Name] == nil then
                rig.bindPose[d.Name] = { d.CFrame:GetComponents() }
            end
        end

        -- 1) Body cage bucket from the LIVE character's cage assets and scales,
        -- placed at the posed clone's part CFrames. Each entry keeps the owning
        -- part name so garment vertices can be skin-weighted to their true part.
        local bucketW = {}
        for _, part in ipairs(char:GetDescendants()) do
            if part:IsA("MeshPart") and part:FindFirstChildOfClass("WrapTarget")
                and not part:FindFirstChildOfClass("WrapLayer") then
                local bodyPart = body:FindFirstChild(part.Name, true)
                local placeCF = (bodyPart and bodyPart:IsA("BasePart"))
                    and bodyPart.CFrame or nil
                local wt = part:FindFirstChildOfClass("WrapTarget")
                if placeCF then
                    local okEm, emT = pcall(function()
                        return AssetService:CreateEditableMeshAsync(Content.fromUri(wt.CageMeshId))
                    end)
                    if okEm and emT then
                        local uvs = _vertexUVs(emT)
                        local ms
                        pcall(function() ms = part.MeshSize end)
                        local sx, sy, sz = 1, 1, 1
                        if ms and ms.X > 1e-4 and ms.Y > 1e-4 and ms.Z > 1e-4 then
                            sx = part.Size.X / ms.X
                            sy = part.Size.Y / ms.Y
                            sz = part.Size.Z / ms.Z
                        end
                        for _, vid in ipairs(emT:GetVertices()) do
                            local u = uvs[vid]
                            if u then
                                local key = fmt("%.3f:%.3f", u[1], u[2])
                                if bucketW[key] == nil then
                                    local pv = emT:GetPosition(vid)
                                    bucketW[key] = {
                                        p = placeCF * Vector3.new(pv.X*sx, pv.Y*sy, pv.Z*sz),
                                        n = part.Name,
                                    }
                                end
                            end
                        end
                        emT:Destroy()
                    end
                end
                paceExtractor()
            end
        end
        local nB = 0
        for _ in pairs(bucketW) do nB += 1 end
        if nB == 0 then
            if dbg then dbg("  DEFORM: no body cage verts readable — skip") end
            pcall(function() body:Destroy() end)
            return
        end
        local function lookup(u, v)
            for _, du in ipairs({0, -0.001, 0.001}) do
                for _, dv in ipairs({0, -0.001, 0.001}) do
                    local hit = bucketW[fmt("%.3f:%.3f", u + du, v + dv)]
                    if hit then return hit end
                end
            end
            return nil
        end

        local liveTorso = char:FindFirstChild("UpperTorso", true)
            or char:FindFirstChild("Torso", true)
        local bodyTorso = body:FindFirstChild("UpperTorso", true)
            or body:FindFirstChild("Torso", true)

        -- 2) per garment: host on the clone, pinned at the live garment's
        -- torso-relative weld offset; deformer cage = reference cage rebuilt to
        -- the body's shape; ENGINE computes the wrap; per-vertex part labels
        -- derived from the nearest cage vertex are saved for exact skinning.
        for _, p in ipairs(garments) do
            local host, liveG
            for _, d in ipairs(body:GetDescendants()) do
                if d:IsA("MeshPart") and d:FindFirstChildOfClass("WrapLayer")
                    and math.abs(d.Size.X - p.size[1]) < 1e-3
                    and math.abs(d.Size.Y - p.size[2]) < 1e-3
                    and math.abs(d.Size.Z - p.size[3]) < 1e-3 then
                    host = d
                    break
                end
            end
            for _, d in ipairs(char:GetDescendants()) do
                if d:IsA("MeshPart") and d:FindFirstChildOfClass("WrapLayer")
                    and math.abs(d.Size.X - p.size[1]) < 1e-3
                    and math.abs(d.Size.Y - p.size[2]) < 1e-3
                    and math.abs(d.Size.Z - p.size[3]) < 1e-3 then
                    liveG = d
                    break
                end
            end
            if host and liveG and liveTorso and bodyTorso then
                pcall(function()
                    host.Anchored = true
                    host.CFrame = bodyTorso.CFrame
                        * liveTorso.CFrame:ToObjectSpace(liveG.CFrame)
                end)
            end
            if host then
                local did = fmt("deformed_%d_%s", player.UserId, p.name)
                local okAll, err = pcall(function()
                    -- The engine pairs the WrapDeformer's cage against the
                    -- sibling WrapLayer's BaseWrap cage — the OUTER envelope
                    -- (CageMeshId), NOT ReferenceMeshId. Proof: feeding the
                    -- reference cage returned the mesh shrunk by exactly one
                    -- garment thickness (0.92->0.68 depth), and feeding the
                    -- body surface compressed the whole coat inward (the
                    -- "sleeves pinched, no collar" A/B). So the deformer cage
                    -- must be where the OUTER cage belongs AFTER the wrap:
                    --     deformer[uv] = outer[uv] + (bodyTarget[uv] - reference[uv])
                    -- which makes the engine-seen displacement equal the true
                    -- wrap field (target - reference). All three cages share
                    -- the canonical UV space (verified exact).
                    local function originCF(comps)
                        if comps and #comps >= 12 then
                            return CFrame.new(unpack(comps))
                        end
                        return CFrame.new()
                    end
                    local ioCF = originCF(p.importOrigin)
                    local tOut = ioCF:Inverse() * originCF(p.cageOrigin)
                    local tRef = ioCF:Inverse() * originCF(p.referenceOrigin)

                    -- reference cage positions by canonical UV (host-mesh-local)
                    local refByUV = {}
                    do
                        local emR = AssetService:CreateEditableMeshAsync(
                            Content.fromUri(p.referenceMeshId))
                        local rUVs = _vertexUVs(emR)
                        for _, vid in ipairs(emR:GetVertices()) do
                            local u = rUVs[vid]
                            if u then
                                local key = fmt("%.3f:%.3f", u[1], u[2])
                                if refByUV[key] == nil then
                                    refByUV[key] = tRef * emR:GetPosition(vid)
                                end
                            end
                        end
                        emR:Destroy()
                    end
                    local function refLookup(u, v)
                        for _, du in ipairs({0, -0.001, 0.001}) do
                            for _, dv in ipairs({0, -0.001, 0.001}) do
                                local hit = refByUV[fmt("%.3f:%.3f", u + du, v + dv)]
                                if hit then return hit end
                            end
                        end
                        return nil
                    end

                    -- outer cage, repositioned to its post-wrap location
                    local emCage = AssetService:CreateEditableMeshAsync(
                        Content.fromUri(p.cageMeshId))
                    local oUVs = _vertexUVs(emCage)
                    local matched = 0
                    local cageP, cageN = {}, {}
                    for _, vid in ipairs(emCage:GetVertices()) do
                        local u = oUVs[vid]
                        if u then
                            local hit = lookup(u[1], u[2])
                            local rp = refLookup(u[1], u[2])
                            if hit and rp then
                                local tp = host.CFrame:PointToObjectSpace(hit.p)
                                local op = tOut * emCage:GetPosition(vid)
                                local np = op + (tp - rp)
                                emCage:SetPosition(vid, np)
                                matched += 1
                                cageP[#cageP + 1] = np
                                cageN[#cageN + 1] = hit.n
                            end
                        end
                    end
                    local old = host:FindFirstChildOfClass("WrapDeformer")
                    if old then old:Destroy() end
                    local wd = Instance.new("WrapDeformer")
                    wd.Parent = host
                    wd:SetCageMeshContent(Content.fromObject(emCage), CFrame.new())
                    task.wait(0.5)
                    local em = wd:CreateEditableMeshAsync()
                    local geom = geomFromEditable(em)
                    if not geom then error("geom walk failed") end
                    -- per-vertex skin labels: nearest deformer-cage vertex's part
                    local partIdx, partList = {}, {}
                    local function idxOf(nm)
                        local i = partIdx[nm]
                        if not i then
                            partList[#partList + 1] = nm
                            i = #partList
                            partIdx[nm] = i
                        end
                        return i
                    end
                    local vparts = {}
                    local nv = #geom.verts / 3
                    for vi = 1, nv do
                        local vx = geom.verts[vi*3 - 2]
                        local vy = geom.verts[vi*3 - 1]
                        local vz = geom.verts[vi*3]
                        local bd, bj = math.huge, nil
                        for ci = 1, #cageP do
                            local c = cageP[ci]
                            local dx, dy, dz = c.X - vx, c.Y - vy, c.Z - vz
                            local dd = dx*dx + dy*dy + dz*dz
                            if dd < bd then bd, bj = dd, ci end
                        end
                        vparts[vi] = bj and idxOf(cageN[bj]) or 0
                        if vi % 16 == 0 then paceExtractor() end
                    end
                    geom.vparts = vparts
                    geom.partNames = partList
                    local okW = pcall(writefile, _geomPath(did),
                        HttpService:JSONEncode(geom))
                    if not okW then error("writefile failed") end
                    p.deformedGeom = did
                    p.bindCFrame = { host.CFrame:GetComponents() }
                    if dbg then
                        dbg(fmt("  DEFORM %s OK -> %s (%d verts, cage %d matched, %d parts labeled)",
                            p.name, did, nv, matched, #partList))
                    end
                end)
                if not okAll and dbg then
                    dbg(fmt("  DEFORM %s FAILED: %s", p.name, tostring(err)))
                end
            elseif dbg then
                dbg(fmt("  DEFORM %s: no host on body source", p.name))
            end
            task.wait()
        end
        pcall(function() body:Destroy() end)
        end)
        _G.ROCORDER_DEFORM_PENDING = math.max(0, (_G.ROCORDER_DEFORM_PENDING or 1) - 1)
        if not okTask and dbg then
            dbg(fmt("  DEFORM task CRASHED: %s", tostring(errTask)))
        end
    end)
end

----------------------------------------------------------------
-- Asset extraction queue — one global worker, frame-health-aware. Designed
-- so an hour-long Instant Replay session with players coming and going doesn't
-- produce constant lag spikes. Processes one asset at a time, only when the
-- last heartbeat dt was healthy. Persistent across reloads.
----------------------------------------------------------------
_G.ROCORDER_EXTRACT_QUEUE = _G.ROCORDER_EXTRACT_QUEUE or {
    queue         = {},      -- ordered list of pending entries
    byId          = {},      -- id -> entry (dedup; entries removed on pop)
    perPlayer     = {},      -- uid -> { name, total, done, failed, missed, ... }
    workerVersion = 0,       -- bumped per reload so stale workers self-exit
    stats         = { totalSeen = 0, done = 0, failed = 0, missed = 0 },
    -- last item we picked up — surfaced in the UI so the user sees activity
    activeKind    = nil,     -- "mesh" / "image"
    activeId      = nil,
    activePlayer  = nil,
}
local Q = _G.ROCORDER_EXTRACT_QUEUE

local function _ensurePlayerStats(uid, displayName)
    if not uid then return nil end
    local ps = Q.perPlayer[uid]
    if not ps then
        ps = {
            uid = uid, name = displayName or ("uid " .. tostring(uid)),
            total = 0, done = 0, failed = 0, missed = 0,
            seenAt = os.clock(), leftAt = nil, lastActivityAt = os.clock(),
        }
        Q.perPlayer[uid] = ps
    elseif displayName then
        ps.name = displayName
    end
    return ps
end

local function _markPlayerLeft(uid)
    local ps = Q.perPlayer[uid]
    if ps and not ps.leftAt then ps.leftAt = os.clock() end
end

-- Persistent ownership map: which players have this asset id in their kit.
-- Survives extraction (Q.byId[id] is removed when the entry finishes; this
-- table sticks around so the IR eviction scanner can decide whether anyone
-- in the live buffer still needs the asset). Lives in _G so script reloads
-- inherit the existing-on-disk attribution.
_G.ROCORDER_ASSET_OWNERS = _G.ROCORDER_ASSET_OWNERS or {}
local ASSET_OWNERS = _G.ROCORDER_ASSET_OWNERS

local function _registerOwner(id, uid)
    if not (id and uid) then return end
    local owners = ASSET_OWNERS[id]
    if not owners then owners = {}; ASSET_OWNERS[id] = owners end
    owners[uid] = true
end

local function _enqueueAsset(id, kind, partInst, partInfo, uid, displayName)
    if not id then return end
    local ps = uid and _ensurePlayerStats(uid, displayName) or nil
    _registerOwner(id, uid)

    -- already on disk (any format) → count as done and skip — UNLESS it's a
    -- stale pre-1.12 mesh geom (GEOM/1, zero UVs). Those get force-deleted and
    -- re-extracted as GEOM/2 with correct UVs. This is the reliable fix for
    -- the "textures show as flat color" bug on assets cached before 1.12.
    if EXTRACTED[id] or _isCached(id) then
        if kind == "mesh" and _geomStaleV1(id) then
            pcall(delfile, _geomPath(id))
            EXTRACTED[id] = nil
            if _G.ROCORDER_CURRENT_DBG then
                pcall(_G.ROCORDER_CURRENT_DBG, fmt(
                    "  mesh %s was stale GEOM/1 (zero UVs) — re-extracting as "
                    .. "GEOM/2", id))
            end
            -- fall through to enqueue for fresh extraction
        else
            if ps then ps.total = ps.total + 1; ps.done = ps.done + 1
                ps.lastActivityAt = os.clock() end
            return
        end
    end

    local entry = Q.byId[id]
    if entry then
        -- already queued — register this part as a backup ref and this player
        -- as an owner. If the first player leaves, we'll use the backup.
        entry.partRefs[#entry.partRefs + 1] = { inst = partInst, info = partInfo }
        if uid then
            if not entry.owners[uid] then
                entry.owners[uid] = true
                if ps then ps.total = ps.total + 1
                    ps.lastActivityAt = os.clock() end
            end
        end
        return
    end

    entry = {
        id = id, kind = kind,
        partRefs = { { inst = partInst, info = partInfo } },
        owners = uid and { [uid] = true } or {},
        enqueuedAt = os.clock(),
    }
    Q.byId[id] = entry
    Q.queue[#Q.queue + 1] = entry
    Q.stats.totalSeen = Q.stats.totalSeen + 1
    if ps then ps.total = ps.total + 1; ps.lastActivityAt = os.clock() end
end

local function _findLivePartRef(entry)
    for _, r in ipairs(entry.partRefs) do
        if r.inst and r.inst.Parent then return r end
    end
    return nil
end

local function _imgRefFromPartInfo(info, entryId)
    if not info then return "rbxassetid://" .. entryId end
    if info.textureId then return info.textureId end
    if info.colorMap  then return info.colorMap  end
    if info.decals then
        for _, d in ipairs(info.decals) do
            if d.texture then
                -- match the decal whose texture corresponds to this id
                if d.texture:find(entryId, 1, true) then return d.texture end
            end
        end
    end
    return "rbxassetid://" .. entryId
end

local function _markEntryDone(entry, dbg)
    EXTRACTED[entry.id] = true
    Q.stats.done = Q.stats.done + 1
    for uid in pairs(entry.owners) do
        local ps = Q.perPlayer[uid]
        if ps then ps.done = ps.done + 1; ps.lastActivityAt = os.clock() end
    end
end

local function _markEntryFailed(entry, wasMissed, dbg)
    Q.stats.failed = Q.stats.failed + 1
    if wasMissed then Q.stats.missed = Q.stats.missed + 1 end
    for uid in pairs(entry.owners) do
        local ps = Q.perPlayer[uid]
        if ps then
            ps.failed = ps.failed + 1
            if wasMissed then ps.missed = ps.missed + 1 end
            ps.lastActivityAt = os.clock()
        end
    end
end

-- Heuristic: does this byte-string look like a real Roblox asset, or like an
-- error page (401/403/HTML/JSON) the CDN handed back with a 2xx status? Used
-- by both the queue worker's HTTP fallback and the legacy downloadAssets
-- pass. Hoisted to module scope: the queue worker (line ~764 below) needs
-- it before the legacy pass defines it locally — without this hoist that
-- call was nil and the fallback threw "attempt to call a nil value", which
-- the worker counted as a failure even when the legacy pass later rescued
-- the same asset over HTTP.
local function looksLikeAsset(b)
    if type(b) ~= "string" or #b < 64 then return false end
    local head = b:sub(1, 8)
    if head:sub(1, 8) == "version " then return true end          -- Roblox mesh
    local b0 = string.byte(b, 1, 1)
    if b0 == 0x89 or b0 == 0xFF or b0 == 0x47 or b0 == 0x42 then    -- PNG/JPG/GIF/BMP/DDS
        return true
    end
    local first = b:sub(1, 1)
    if first == "{" or first == "<" then return false end          -- JSON / XML / HTML
    local probe = b:sub(1, 256)
    if probe:find("Unauthorized") or probe:find("Forbidden")
        or probe:find("InsufficientPermission") or probe:find("\"errors\"") then
        return false
    end
    return true  -- unknown-but-binary; let the importer decide
end

-- Try the extractor path; if it fails or no live part remains, try a one-shot
-- authenticated HTTP fetch. Returns true if the asset ended up on disk.
--
-- Parallel-Luau experiment (1.9.15 / 1.9.16) FAILED. Roblox's client-side
-- editable APIs are too restrictive: not just CreateEditable*Async but also
-- EditableMesh:GetVertices and (likely) every other editable read method
-- refuses parallel context. The probe at module load still runs and prints
-- the result (useful diagnostic), but _processOne no longer attempts to
-- desync — every API call below would just throw and the entry would fall
-- through to HTTP fallback, losing the .geom.json output we want. Better
-- to keep the existing 160 ms stalls than to lose every mesh extraction.
local function _processOne(entry, dbg)
    -- Hard dedup guard. A duplicate entry for the same id can exist due to a
    -- race: entry A is popped (removed from Q.byId) and mid-extraction —
    -- EXTRACTED not yet set, file not yet written — when a second enqueue
    -- for the same id (e.g. a t-shirt that's BOTH a torso decal AND a
    -- clothing entry) slips through the enqueue-time dedup and creates entry
    -- B. By the time B is processed, A has finished. This guard makes B a
    -- no-op instead of a second expensive CreateEditable*Async + write.
    -- Counters stay balanced: B's owners got total+1 at enqueue, this gives
    -- them done+1.
    if EXTRACTED[entry.id] or _isCached(entry.id) then
        EXTRACTED[entry.id] = true
        _markEntryDone(entry, dbg)
        if dbg then
            dbg(fmt("  EXTRACT %s %s skipped (already extracted — duplicate entry)",
                entry.kind, entry.id))
        end
        return true
    end

    local ref = _findLivePartRef(entry)
    local body, err

    if ref then
        if entry.kind == "mesh" then
            local geom
            geom, err = extractMeshFromPart(ref.inst, ref.info)
            if geom then
                -- Chunked encode with pacing between subarrays; a single
                -- HttpService:JSONEncode of a 500 KB mesh was a ~100 ms stall.
                body, err = _encodeGeomChunked(geom)
            end
        else
            local imgRef = _imgRefFromPartInfo(ref.info, entry.id)
            body, err = extractImageFromContent(imgRef)
        end
    end

    -- *** No-live-part MESH path (Stage 1) ***
    --
    -- extractMeshFromPart above needs a live BasePart. When the owning part is
    -- already gone — player left, tool unequipped, accessory removed — a mesh
    -- entry used to fall straight to HTTP, which 401s on off-sale UGC (this is
    -- how departed players' heads/accessories were lost). But
    -- CreateEditableMeshAsync reads the engine's loaded copy BY ASSET ID, so as
    -- long as the mesh is still in the client's content cache we can extract it
    -- with no live instance. Mirrors the clothing/no-part image path below.
    if not body and entry.kind == "mesh" then
        local meshRef
        for _, r in ipairs(entry.partRefs) do
            if r.info and r.info.meshId then meshRef = r.info.meshId; break end
        end
        meshRef = meshRef or ("rbxassetid://" .. entry.id)
        local geom
        geom, err = extractMeshFromPart(nil, { meshId = meshRef })
        if geom then
            body, err = _encodeGeomChunked(geom)
            if body and dbg then
                dbg(fmt("  EXTRACT mesh %s via EditableMesh (no-live-part path)",
                    entry.id))
            end
        end
    end

    -- *** Clothing / no-live-part image path (NEW in 1.9.22) ***
    --
    -- This is the fix for "restricted clothing won't download". Clothing
    -- templates (Shirt.ShirtTemplate / Pants.PantsTemplate) enqueue with
    -- partInst = nil — they're not a single BasePart. So `ref` above is
    -- nil for them and the EditableImage path was SKIPPED ENTIRELY; they
    -- fell straight to the HTTP fallback, which 401s on off-sale / private
    -- UGC. We never once tried EditableImage on clothing.
    --
    -- But EditableImage is exactly what bypassed CDN auth for every other
    -- asset: it reads the bytes the CLIENT already has loaded for
    -- rendering, regardless of whether our account can fetch the asset
    -- from the CDN. The clothing is being rendered on a present player, so
    -- the bytes ARE in the client. Feed the asset id straight to
    -- CreateEditableImageAsync via Content.fromUri.
    --
    -- We try several content-ref forms because a ShirtTemplate URL may
    -- resolve through different shapes depending on Roblox version:
    --   1. the exact stored ref (original URL form)
    --   2. rbxassetid://<id>
    --   3. the live Shirt/Pants instance's template read off the character
    if not body and entry.kind == "image" then
        local tried = {}
        local function tryRef(c)
            if not c or tried[c] then return false end
            tried[c] = true
            local b, e = extractImageFromContent(c)
            if b then body = b; err = nil; return true end
            err = e
            return false
        end

        -- (1) and (2): stored ref forms
        for _, r in ipairs(entry.partRefs) do
            if r.info and r.info.textureId and tryRef(r.info.textureId) then break end
        end
        if not body then tryRef("rbxassetid://" .. entry.id) end

        -- (3): pull the live Shirt/Pants template off any owning player's
        -- character. This gets the exact Content the engine resolved, which
        -- can differ from the raw stored URL.
        if not body then
            for uid in pairs(entry.owners) do
                local plr = Players:GetPlayerByUserId(uid)
                local char = plr and plr.Character
                if char then
                    for _, inst in ipairs(char:GetChildren()) do
                        local tmpl
                        if inst:IsA("Shirt") then tmpl = inst.ShirtTemplate
                        elseif inst:IsA("Pants") then tmpl = inst.PantsTemplate
                        elseif inst:IsA("ShirtGraphic") then tmpl = inst.Graphic end
                        if tmpl and tmpl ~= "" and _assetIdFromRef(tmpl) == entry.id then
                            if tryRef(tmpl) then break end
                        end
                    end
                end
                if body then break end
            end
        end

        if body and dbg then
            dbg(fmt("  EXTRACT image %s via EditableImage (clothing/no-part path)",
                entry.id))
        end

        -- (4) Decal-preload fallback. Forces ContentProvider:PreloadAsync to
        -- actually fetch the bytes if the client hasn't rendered them yet
        -- (which happens on composite-rendered avatar clothing — the client
        -- gets the pre-baked composite PNG, not the source shirt/pants, so
        -- Content.fromUri above had nothing in cache to read). The Decal
        -- path attaches a Decal whose Texture = rbxassetid://<id>, awaits
        -- PreloadAsync, then EditableImages it through Content.fromObject.
        -- Only meaningful for IMAGES — meshes will fail at "could not set
        -- Decal.Texture" and we fall straight through to HTTP, same as
        -- before.
        if not body then
            local b, e = _extractImageViaDecal("rbxassetid://" .. entry.id, dbg)
            if b then
                body = b; err = nil
                if dbg then
                    dbg(fmt("  EXTRACT image %s via Decal preload", entry.id))
                end
            elseif dbg then
                dbg(fmt("  EXTRACT image %s Decal preload failed: %s",
                    entry.id, tostring(e)))
            end
        end
    end

    if body then
        local path = (entry.kind == "mesh") and _geomPath(entry.id) or _imgPath(entry.id)
        if pcall(writefile, path, body) then
            _markEntryDone(entry, dbg)
            if dbg then
                dbg(fmt("  EXTRACT %s %s OK (%d bytes, queued for %.1fs)",
                    entry.kind, entry.id,
                    #body, os.clock() - entry.enqueuedAt))
            end
            return true
        end
    end

    -- HTTP fallback. Used for two cases:
    --
    --   1. The player left mid-session and their parts were destroyed before
    --      we got to them in the queue. EditableMesh/Image require a live
    --      instance, HTTP doesn't.
    --   2. Clothing templates (Shirt.ShirtTemplate, Pants.PantsTemplate).
    --      AssetService:CreateEditableImageAsync does NOT accept clothing
    --      asset IDs — the engine has no public read-back API for them. So
    --      they always come through this path even when the player is live.
    --      The Roblox CDN does serve them publicly though, so the auth'd
    --      request reliably gets the same bytes the engine loaded.
    --
    -- Two attempts × two endpoints with a brief backoff between rounds.
    -- Most clothing fetches succeed on attempt 1; the retry handles 429
    -- rate-limits and transient CDN hiccups that are otherwise visible as
    -- "couldn't be fetched" failures.
    if httpRequest then
        local urls = {
            "https://assetdelivery.roblox.com/v1/asset/?id=" .. entry.id,
            "https://assetdelivery.roblox.com/v2/asset/?id=" .. entry.id,
        }
        local lastErr
        local sawAuthFailure = false  -- 401/403 means "we don't have access";
                                      -- retrying with the same credentials won't
                                      -- change that. Fail fast to avoid blowing
                                      -- 1-2 s per off-sale/private asset.
        for attempt = 1, 2 do
            for _, url in ipairs(urls) do
                local okr, resp = pcall(httpRequest, {
                    Url = url, Method = "GET",
                    Headers = {
                        ["User-Agent"]      = "Roblox/WinInet",
                        ["Roblox-Place-Id"] = tostring(game.PlaceId),
                    },
                })
                if okr and type(resp) == "table" then
                    local code = resp.StatusCode or resp.Status or 200
                    if resp.Body and code >= 200 and code < 300 and looksLikeAsset(resp.Body) then
                        if pcall(writefile, _binPath(entry.id), resp.Body) then
                            _markEntryDone(entry, dbg)
                            if dbg then
                                dbg(fmt("  EXTRACT %s %s OK via HTTP fallback "
                                    .. "(%d bytes, attempt %d)",
                                    entry.kind, entry.id, #resp.Body, attempt))
                            end
                            return true
                        end
                    else
                        lastErr = fmt("HTTP %s", tostring(code))
                        if code == 401 or code == 403 then
                            sawAuthFailure = true
                            break  -- both endpoints check the same auth;
                                   -- a 401 from v1 means v2 will 401 too.
                        end
                    end
                else
                    lastErr = tostring(resp)
                end
            end
            if sawAuthFailure then break end  -- don't waste the retry round
            if attempt < 2 then task.wait(0.8) end
        end
        err = err or lastErr
    end

    -- Was an in-engine extraction even possible? Clothing templates
    -- (Shirt/Pants) enqueue with partInst = nil because they aren't
    -- BaseParts — AssetService:CreateEditableImageAsync rejects their IDs,
    -- so they ALWAYS go through HTTP. If THAT also failed it's an
    -- inaccessible asset (off-sale UGC, private), not "player left".
    --
    -- For entries that DID have a partInst but lost it, distinguish two
    -- sub-cases: was the player still in the game (so the part itself was
    -- destroyed — tool unequipped, accessory removed, script-deleted), or
    -- has the player actually disconnected? The previous "player left"
    -- label fired for both, which read as confusing in logs where nobody
    -- had left.
    local hadAnyPart = false
    for _, r in ipairs(entry.partRefs) do
        if r.inst then hadAnyPart = true; break end
    end
    local ownerStillHere = false
    if hadAnyPart and ref == nil then
        for uid in pairs(entry.owners) do
            if Players:GetPlayerByUserId(uid) then
                ownerStillHere = true; break
            end
        end
    end
    -- "missed" stat counts only true disconnects.
    local missed = hadAnyPart and (ref == nil) and not ownerStillHere
    _markEntryFailed(entry, missed, dbg)
    if dbg then
        local tag
        if not hadAnyPart then
            tag = " (asset not publicly accessible — likely off-sale / "
                .. "private clothing / restricted UGC)"
        elseif ref == nil and ownerStillHere then
            tag = " (part instance destroyed — tool unequipped / "
                .. "accessory removed / script deleted)"
        elseif ref == nil then
            tag = " (player left before extraction)"
        else
            tag = ""
        end
        dbg(fmt("  EXTRACT %s %s FAILED%s — %s",
            entry.kind, entry.id, tag,
            tostring(err or "no path produced bytes")))
    end
    return false
end

-- Worker — single global coroutine. Drains the queue continuously, yielding
-- one frame between entries so the game gets to breathe. Politeness comes
-- from `extractMeshFromPart` yielding every 500 verts/faces.
--
-- Robustness: the worker writes its heartbeat timestamp to Q.lastIterationAt
-- every iteration. A separate watchdog respawns the worker if it dies. The
-- iteration body is double-pcall'd so nothing inside can silently kill it.
local function _startExtractorWorker()
    if not EXTRACT_OK then return end
    Q.workerVersion = (Q.workerVersion or 0) + 1
    local myVersion = Q.workerVersion
    Q.lastIterationAt = os.clock()
    Q.iterations = 0
    print("[ROCORDER] asset extractor worker v"
        .. tostring(myVersion) .. " starting")
    task.spawn(function()
        while Q.workerVersion == myVersion do
            -- Outer pcall: catches ANYTHING inside one iteration (including
            -- errors in queue manipulation, perPlayer updates, etc.) so a
            -- single bad extract or a typo can't take the whole loop down.
            pcall(function()
                Q.lastIterationAt = os.clock()
                Q.iterations = (Q.iterations or 0) + 1

                if #Q.queue == 0 then
                    Q.activeId = nil; Q.activeKind = nil; Q.activePlayer = nil
                    task.wait(0.1)
                    return
                end

                -- Extraction-timing mode (1.20.2, IR-extended 1.21.1).
                -- "capturing" = a full Start/Stop session is active OR
                -- Instant Replay is buffering. Both modes throttle/pause
                -- whenever capture is happening; outside capture the worker
                -- runs flat-out.
                --
                -- Defer: hold the queue entirely while capturing. For full
                -- recordings the queue drains at Stop (rec.session goes nil,
                -- the worker resumes via EditableMesh, and _downloadAssets
                -- runs HTTP fallback in parallel). For IR-only, the
                -- targeted-drain in rec:SaveReplay extracts JUST the assets
                -- referenced in the saved window (so we never stall the
                -- save by draining hours of accumulated queue).
                --
                -- Quiet: same gate, softer action — extract during capture
                -- but only when the last heartbeat dt is well under target
                -- (< 5 ms = frame is genuinely idle). Game under load? Wait
                -- and try next iteration. Same correctness as Live, much
                -- less perceived stutter during competitive play.
                local mode = (rec and rec.cfg and rec.cfg.EXTRACT_MODE) or "Quiet"
                -- [2.5.1/EXTRACTOFF] "Off" means OFF, at the source. MEASURED
                -- 2026-08-18: with DOWNLOAD_ASSETS=false and EXTRACT_MODE=Defer
                -- the assets folder still reached 818 MB, because Defer only
                -- postpones while CAPTURING and drains at Stop, and
                -- DOWNLOAD_ASSETS gates the network fetch, not engine-side
                -- extraction. Gated here so nothing is queued either.
                if mode == "Off" then
                    task.wait(1)
                    return
                end
                local capturing = rec and (rec.session
                    or (rec.cfg and rec.cfg.IR_ENABLED and rec.replay))
                if mode == "Defer" and capturing then
                    task.wait(0.2)
                    return
                end
                if mode == "Quiet" and capturing then
                    local dt = _G.ROCORDER_FRAME_DELTA or (1 / 60)
                    if dt > 0.005 then
                        task.wait(0.05)
                        return
                    end
                end

                local entry = table.remove(Q.queue, 1)
                if not entry then return end
                Q.byId[entry.id] = nil
                Q.activeId = entry.id
                Q.activeKind = entry.kind
                for uid in pairs(entry.owners) do
                    local ps = Q.perPlayer[uid]
                    if ps then Q.activePlayer = ps.name; break end
                end

                local ok, err = pcall(_processOne, entry,
                    _G.ROCORDER_CURRENT_DBG)
                if not ok then
                    pcall(_markEntryFailed, entry, false)
                    if _G.ROCORDER_CURRENT_DBG then
                        pcall(_G.ROCORDER_CURRENT_DBG, fmt(
                            "  EXTRACT %s %s threw: %s",
                            entry.kind, entry.id, tostring(err)))
                    end
                end
                task.wait()
            end)
        end
        print("[ROCORDER] asset extractor worker v"
            .. tostring(myVersion) .. " exiting (replaced by v"
            .. tostring(Q.workerVersion) .. ")")
    end)
end

-- Watchdog — checks every 3 seconds whether the worker has updated its
-- heartbeat. If the queue is non-empty but the worker has been silent for
-- more than 5 seconds, respawn it. Also self-exits when its workerVersion
-- gets bumped (so reloads don't accumulate watchdogs).
local function _startWatchdog()
    if not EXTRACT_OK then return end
    local myWatchdogVersion = (Q.watchdogVersion or 0) + 1
    Q.watchdogVersion = myWatchdogVersion
    task.spawn(function()
        while Q.watchdogVersion == myWatchdogVersion do
            task.wait(3.0)
            local age = os.clock() - (Q.lastIterationAt or 0)
            if #Q.queue > 0 and age > 5.0 then
                warn(fmt("[ROCORDER] extractor worker silent for %.1fs with "
                    .. "%d items queued — respawning", age, #Q.queue))
                _startExtractorWorker()
            end
        end
    end)
end

-- ============================================================================
-- Instant-Replay cache pruning.
--
-- IR keeps an N-second rolling buffer. Players who join and leave outside
-- that window are deadweight — their assets will never be referenced by any
-- saveable replay. Without pruning, an hour-long IR session in a busy game
-- can accumulate hundreds of MB of meshes/textures from people who came,
-- left, and never made it into a saved clip.
--
-- The scanner:
--   1. Runs only when IR is on AND no normal recording session is active.
--   2. For each known asset id, checks whether any owning player was seen
--      within (IR_BUFFER_SEC + 5s) on the recording side. If not, deletes
--      every form of the file (.geom.json / .rgba / bare) and forgets it.
--   3. Skips if a save is in progress (set by SaveReplay).
-- ============================================================================
_G.ROCORDER_SAVE_IN_PROGRESS = _G.ROCORDER_SAVE_IN_PROGRESS or false

-- Collect every asset id that any saved .rig.json on disk references. The
-- ROCORDER/assets/ folder is SHARED across all recordings on disk — evicting
-- an id that an older saved .rec still references would silently corrupt
-- that recording on import. Cheap regex scrape (avoids full JSONDecode) of
-- the long numeric ids out of each .rig.json body.
local function _collectKeptAssetIds()
    local kept = {}
    if not (listfiles and readfile) then return kept end
    local ok, files = pcall(listfiles, FOLDER)
    if not ok or type(files) ~= "table" then return kept end
    for _, path in ipairs(files) do
        local norm = path:gsub("\\", "/")
        if norm:sub(-9) == ".rig.json" then
            local okR, body = pcall(readfile, path)
            if okR and type(body) == "string" then
                for id in body:gmatch("(%d%d%d%d%d+)") do
                    kept[id] = true
                end
            end
        end
    end
    return kept
end

local function _evictStaleIRAssets(rec)
    if not rec or not rec.cfg then return end
    if not rec.cfg.IR_ENABLED then return end
    if rec.session then return end  -- normal recording running -> never evict
    if _G.ROCORDER_SAVE_IN_PROGRESS then return end
    if not (delfile and isfile) then return end

    local tracker = rec.tracker
    if not tracker then return end
    local now = os.clock()
    local windowSec = (rec.cfg.IR_BUFFER_SEC or 30) + 5.0
    local kept = _collectKeptAssetIds()
    local evicted = 0
    local keptCount = 0
    local filesDeleted = 0

    for id, owners in pairs(ASSET_OWNERS) do
        if kept[id] then
            -- Referenced by a saved recording — must not delete.
            keptCount = keptCount + 1
        else
            local anyLive = false
            for uid in pairs(owners) do
                local e = tracker.tracked[uid]
                if e and e.lastSeenClock and (now - e.lastSeenClock) <= windowSec then
                    anyLive = true
                    break
                end
            end
            if not anyLive then
                for _, path in ipairs({_geomPath(id), _imgPath(id), _binPath(id)}) do
                    if isfile(path) then
                        if pcall(delfile, path) then
                            filesDeleted = filesDeleted + 1
                        end
                    end
                end
                ASSET_OWNERS[id] = nil
                EXTRACTED[id] = nil
                evicted = evicted + 1
            end
        end
    end

    if evicted > 0 and _G.ROCORDER_CURRENT_DBG then
        pcall(_G.ROCORDER_CURRENT_DBG, fmt(
            "IR cache: evicted %d stale asset(s) (%d files deleted, %d kept "
            .. "by saved recordings) — buffer window %.0fs",
            evicted, filesDeleted, keptCount, windowSec))
    end
end

local function _startEvictionScanner(rec)
    if not EXTRACT_OK then return end
    Q.evictVersion = (Q.evictVersion or 0) + 1
    local myV = Q.evictVersion
    task.spawn(function()
        -- Initial 10s grace so a freshly-joined player isn't evicted before
        -- their first tick lands in the buffer.
        task.wait(10.0)
        while Q.evictVersion == myV do
            pcall(_evictStaleIRAssets, rec)
            task.wait(3.0)
        end
    end)
end

-- Public enqueue helper used by Tracker:ensure. Walks a single (part, partInfo)
-- and enqueues every asset reference. Cheap — no yields, just bookkeeping.
local function enqueuePartAssets(part, partInfo, uid, displayName)
    if not isfolder(ASSETS_FOLDER) then pcall(makefolder, ASSETS_FOLDER) end
    local meshId = _assetIdFromRef(partInfo.meshId)
    if meshId then
        _enqueueAsset(meshId, "mesh", part, partInfo, uid, displayName)
    end
    local imgs = {}
    if partInfo.textureId      then imgs[#imgs+1] = partInfo.textureId      end
    if partInfo.colorMap       then imgs[#imgs+1] = partInfo.colorMap       end
    if partInfo.overlayTexture then imgs[#imgs+1] = partInfo.overlayTexture end
    if partInfo.decals then
        for _, d in ipairs(partInfo.decals) do
            if d.texture then imgs[#imgs+1] = d.texture end
        end
    end
    for _, ref in ipairs(imgs) do
        local id = _assetIdFromRef(ref)
        if id then
            _enqueueAsset(id, "image", part, partInfo, uid, displayName)
        end
    end
end

local function enqueueClothing(clothing, uid, displayName)
    if not clothing then return end
    for _, key in ipairs({ "shirt", "pants", "tshirt" }) do
        local ref = clothing[key]
        local id = _assetIdFromRef(ref)
        if id then
            -- partInst is nil — clothing isn't a single BasePart. _processOne
            -- detects the no-live-part case and routes the id through
            -- CreateEditableImageAsync (Content.fromUri) before falling back
            -- to HTTP. EditableImage reads the bytes the client already
            -- rendered, so it works even for off-sale/private clothing the
            -- CDN would 401.
            _enqueueAsset(id, "image", nil, { textureId = ref }, uid, displayName)
        end
    end
end

-- Stage 3a: point an avatar's body parts at the composited body texture and
-- generate that texture once. Gated to R6-style template-space bodies (R6 +
-- Custom rigs with classic R6 body-part names); R15 and custom-UV meshes need
-- the geometry reprojection (Stage 3b) and keep the per-part Stage 0 path.
-- bakedTextureId is set synchronously (so it's always in the rig.json when
-- clothing is present); the comp_<uid>.rgba file is generated async so ENSURE
-- never stalls. If generation fails or hasn't finished by save, the importer
-- finds no comp_<uid>.rgba and falls back to the Stage 0 clothing path.
local _R6_BODY_NAMES = {
    ["Torso"] = true, ["Left Arm"] = true, ["Right Arm"] = true,
    ["Left Leg"] = true, ["Right Leg"] = true,
}
_G.ROCORDER_COMPOSITE_DONE = _G.ROCORDER_COMPOSITE_DONE or {}
local COMPOSITE_DONE = _G.ROCORDER_COMPOSITE_DONE
local function _applyBodyComposite(char, rig, uid, dbg)
    -- DISABLED (1.27.1): the single-canvas composite is fundamentally wrong for
    -- R6 classic clothing — the template reuses the same limb cells for arms
    -- (shirt) and legs (pants), so merging both onto one texture made the pants
    -- overwrite the arm cells (arms rendered with the leg texture). The
    -- per-part path (shirt->arms, pants->legs) is correct. Kept for reference in
    -- case a PER-PART composite is revisited later.
    do return end
    if not (rig and rig.clothing and (rig.clothing.shirt or rig.clothing.pants)) then return end
    if rig.rigType == "R15" then return end   -- template-space composite is R6-only
    local compId = "comp_" .. tostring(uid)
    local applied = false
    for _, p in ipairs(rig.parts) do
        if _R6_BODY_NAMES[p.name] then p.bakedTextureId = compId; applied = true end
    end
    if not applied then return end
    if not COMPOSITE_DONE[uid] then
        COMPOSITE_DONE[uid] = true
        task.spawn(function()
            local ok = _compositeBodyTexture(char, rig.clothing, uid, dbg)
            if not ok then COMPOSITE_DONE[uid] = nil end   -- allow retry on respawn
        end)
    end
end

-- Public read-only snapshot for the UI status loop.
local function queueSnapshot()
    return {
        queued       = #Q.queue,
        done         = Q.stats.done,
        failed       = Q.stats.failed,
        missed       = Q.stats.missed,
        totalSeen    = Q.stats.totalSeen,
        activeId     = Q.activeId,
        activeKind   = Q.activeKind,
        activePlayer = Q.activePlayer,
        perPlayer    = Q.perPlayer,
        workerAgeSec = os.clock() - (Q.lastIterationAt or 0),
        iterations   = Q.iterations or 0,
    }
end

----------------------------------------------------------------
-- Rig capture
----------------------------------------------------------------
-- Normalize an asset reference (a string ContentId or a Content object) to a
-- string that still carries the numeric asset id, or nil. Cage-mesh properties
-- vary in type (Content vs ContentId) across engine versions, and collectAssetIds
-- only parses strings.
local function _assetRefStr(v)
    if type(v) == "string" then
        return (v ~= "" and v:match("%d%d%d%d+")) and v or nil
    elseif typeof(v) == "Content" then
        local s = tostring(v)
        return (s and s:match("%d%d%d%d+")) and s or nil
    end
    return nil
end

-- Pull every asset reference + geometry hint off a single BasePart so the
-- Blender importer can fetch the real mesh + texture instead of a box.
-- Handles MeshPart (MeshId/TextureID/SurfaceAppearance) AND legacy
-- Part+SpecialMesh hats/gear (SpecialMesh.MeshId/TextureId/Scale).
local function partInfo(part, boneName)
    local cf = part.CFrame
    local info = {
        name         = boneName,
        className    = part.ClassName,
        size         = { part.Size.X, part.Size.Y, part.Size.Z },
        color        = { part.Color.R, part.Color.G, part.Color.B },
        transparency = part.Transparency,
        restCFrame   = { cf:GetComponents() },
    }
    if part:IsA("Part") then
        info.shape = part.Shape.Name
    elseif part:IsA("MeshPart") then
        info.shape = "MeshPart"
        local ok, m = pcall(function() return part.MeshId end)
        if ok and m and m ~= "" then info.meshId = m end
        local ok2, tx = pcall(function() return part.TextureID end)
        if ok2 and tx and tx ~= "" then info.textureId = tx end
    elseif part:IsA("WedgePart") then
        info.shape = "Wedge"
    else
        info.shape = "Block"
    end

    -- legacy SpecialMesh (Part-based hats/tools/classic heads):
    -- MeshId/TextureId/Scale + MeshType (Head/Sphere/Cylinder/FileMesh/...)
    local sm = part:FindFirstChildOfClass("SpecialMesh")
        or part:FindFirstChildOfClass("FileMesh")
    if sm then
        local ok, mid = pcall(function() return sm.MeshId end)
        if ok and mid and mid ~= "" then info.meshId = mid; info.shape = "FileMesh" end
        local ok2, tid = pcall(function() return sm.TextureId end)
        if ok2 and tid and tid ~= "" then info.textureId = tid end
        local oksc, sc = pcall(function() return sm.Scale end)
        if oksc and sc then info.meshScale = { sc.X, sc.Y, sc.Z } end
        local okmt, mt = pcall(function() return sm.MeshType end)
        if okmt and mt then info.meshType = mt.Name end
    end

    -- SurfaceAppearance PBR maps (modern layered clothing / accessories).
    -- These parts frequently have NO classic TextureID — their whole look is
    -- the SurfaceAppearance. ColorMap is the albedo; NormalMap / MetalnessMap /
    -- RoughnessMap add surface detail. AlphaMode decides how the color map's
    -- alpha reads: "Transparency" = real see-through (lashes, brows, cut-out
    -- garment edges), "Overlay" = blend over the base color/texture. The
    -- importer needs AlphaMode to avoid painting transparent cut-outs as solid
    -- colored cards.
    local sa = part:FindFirstChildOfClass("SurfaceAppearance")
    if sa then
        local function saId(prop)
            local ok, v = pcall(function() return sa[prop] end)
            if ok and v and v ~= "" then return v end
            return nil
        end
        info.colorMap     = saId("ColorMap")
        info.normalMap    = saId("NormalMap")
        info.metalnessMap = saId("MetalnessMap")
        info.roughnessMap = saId("RoughnessMap")
        local okA, am = pcall(function() return sa.AlphaMode end)
        if okA and am then info.colorMapAlpha = am.Name end
    end

    -- Layered clothing (3D garments: hoodies, jackets, layered pants, lashes…).
    -- A garment's WrapLayer holds the reference cage Roblox morphs onto the body;
    -- each body part's WrapTarget holds the destination cage. Capturing both cage
    -- meshes (they extract through the same GEOM path, UVs included) lets the
    -- importer replicate the fit instead of importing the un-morphed reference.
    local wl = part:FindFirstChildOfClass("WrapLayer")
    if wl then
        info.layered = true
        local okc, c = pcall(function() return wl.CageMeshId end)
        if okc then info.cageMeshId = _assetRefStr(c) end
        -- ReferenceMeshId: the INNER cage — the reference body shape the garment
        -- was authored around. THIS is the deformation source: Roblox morphs
        -- reference cage -> the avatar's WrapTarget cage (matched by the shared
        -- canonical cage UV) and the garment rides that smooth field, which
        -- preserves its thickness/volume automatically. CageMeshId is the OUTER
        -- cage — the garment's outer envelope, used only as the wrap target for
        -- the NEXT layer stacked on top (see Order).
        local okr, rm = pcall(function() return wl.ReferenceMeshId end)
        if okr then info.referenceMeshId = _assetRefStr(rm) end
        local oko, o = pcall(function() return wl.Order end)
        if oko and type(o) == "number" then info.wrapOrder = o end
        local okp, pf = pcall(function() return wl.Puffiness end)
        if okp and type(pf) == "number" then info.puffiness = pf end
        -- Origins: CFrames that position each cage relative to the render mesh.
        -- The extracted meshes are bbox-centred, so these are the only way to
        -- know where the garment sits on its full-body cages.
        local okco, co = pcall(function() return wl.CageOrigin end)
        if okco and typeof(co) == "CFrame" then info.cageOrigin = { co:GetComponents() } end
        local okio, io = pcall(function() return wl.ImportOrigin end)
        if okio and typeof(io) == "CFrame" then info.importOrigin = { io:GetComponents() } end
        local okro, ro = pcall(function() return wl.ReferenceOrigin end)
        if okro and typeof(ro) == "CFrame" then info.referenceOrigin = { ro:GetComponents() } end
    end
    local wt = part:FindFirstChildOfClass("WrapTarget")
    if wt then
        local okc, c = pcall(function() return wt.CageMeshId end)
        if okc then info.wrapTargetCage = _assetRefStr(c) end
        -- Body-side origins too: this avatar's cages happened to sit right with
        -- no adjustment, but other bodies may need them.
        local okco, co = pcall(function() return wt.CageOrigin end)
        if okco and typeof(co) == "CFrame" then info.wrapTargetCageOrigin = { co:GetComponents() } end
        local okio, io = pcall(function() return wt.ImportOrigin end)
        if okio and typeof(io) == "CFrame" then info.wrapTargetImportOrigin = { io:GetComponents() } end
    end

    -- Decals / Textures on the part (the classic FACE lives here, plus logos
    -- and surface images). Texture is a subclass of Decal, so this catches both.
    local decals = {}
    for _, d in ipairs(part:GetChildren()) do
        if d:IsA("Decal") then
            local okt, tx = pcall(function() return d.Texture end)
            if okt and tx and tx ~= "" then
                local face = "Front"
                local okf, fc = pcall(function() return d.Face end)
                if okf and fc then face = fc.Name end
                decals[#decals + 1] = {
                    name = d.Name, texture = tx, face = face,
                    isTexture = d:IsA("Texture"),
                }
            end
        end
    end
    if #decals > 0 then info.decals = decals end

    -- Visibility / cull classification (Stage 2). `rendered` = the part
    -- actually contributes pixels in-game. Effective transparency combines
    -- Transparency with LocalTransparencyModifier the SCREEN way
    -- (1-(1-a)(1-b)): games routinely hide a part from the LOCAL view via
    -- LocalTransparencyModifier while leaving Transparency=0, and those used
    -- to import as solid boxes that override the real mesh. A part that is
    -- effectively invisible AND has no drawable surface (no mesh / decal /
    -- texture / colorMap) is a collision/hitbox volume — the importer culls
    -- it (keeping its bone so joints don't break).
    local baseT = info.transparency or 0
    local okLTM, ltm = pcall(function() return part.LocalTransparencyModifier end)
    if not (okLTM and type(ltm) == "number") then ltm = 0 end
    local effT = 1 - (1 - baseT) * (1 - ltm)
    local hasDrawable = (info.meshId ~= nil) or (info.textureId ~= nil)
        or (info.colorMap ~= nil) or (info.decals ~= nil)
    if effT >= 0.99 and not hasDrawable then
        info.rendered = false
        info.cullReason = fmt("invisible (effTransparency %.2f) + no drawable "
            .. "— collision/hitbox volume", effT)
    else
        info.rendered = true
    end

    return info
end

-- Deep-scan a character into an ordered part list. Direct-child BaseParts
-- come first (these are the rig body parts that Motor6D joints reference by
-- name); everything else attached (accessory Handles, tool parts, nested
-- meshes) follows. Returns rig (parts + joints) and refs = { {name, inst}, ... }
-- where `inst` is a live Instance reference (so duplicate-named accessory
-- parts each resolve to the right object every tick).
-- CharacterMesh: Roblox's canonical R6 body-part appearance override. A
-- CharacterMesh instance parented to the Character targets a BodyPart enum
-- and supplies a MeshId + BaseTextureId + OverlayTextureId. Games like
-- Violence District use this to replace blocky R6 body parts with sculpted
-- meshes; without these helpers we'd capture the original Block parts and
-- import boxes. Used by captureRig (initial / respawn) AND by the throttled
-- _rescanExistingAssets so a CharacterMesh added/changed mid-game also
-- lands — without this, _rescanExistingAssets's partInfo() rebuild on a
-- Block body part would silently erase the override that captureRig set.
local CMESH_PART_MAP = {
    Head = "Head", Torso = "Torso",
    LeftArm  = "Left Arm",  RightArm = "Right Arm",
    LeftLeg  = "Left Leg",  RightLeg = "Right Leg",
}
local function _cmRefOrNil(id)
    local n = tonumber(id)
    if not n or n == 0 then return nil end
    return "rbxassetid://" .. tostring(n)
end
local function collectCharacterMeshOverrides(char)
    local out = {}
    for _, child in ipairs(char:GetChildren()) do
        if child:IsA("CharacterMesh") then
            local okBP, bp = pcall(function() return child.BodyPart end)
            if okBP and bp then
                local partName = CMESH_PART_MAP[bp.Name]
                if partName then
                    local mid = _cmRefOrNil(child.MeshId)
                    if mid then
                        out[partName] = {
                            meshId      = mid,
                            baseTexture = _cmRefOrNil(child.BaseTextureId),
                            overlayTex  = _cmRefOrNil(child.OverlayTextureId),
                        }
                    end
                end
            end
        end
    end
    return out
end
local function applyCharacterMeshOverride(partRec, o)
    partRec.meshId   = o.meshId
    partRec.shape    = "CharacterMesh"
    partRec.charMesh = true
    if o.baseTexture and not partRec.textureId then
        partRec.textureId = o.baseTexture
    end
    if o.overlayTex then
        partRec.overlayTexture = o.overlayTex
    end
end
local function applyCharacterMeshOverrides(parts, overrides)
    local applied = 0
    for _, partRec in ipairs(parts) do
        local o = overrides[partRec.name]
        if o then applyCharacterMeshOverride(partRec, o); applied = applied + 1 end
    end
    return applied
end

-- ============================================================================
-- POV viewmodel — first-person hand/gun rig used by FPS games.
--
-- The viewmodel is a separate Model parented OUTSIDE every player's Character
-- (usually `workspace.CurrentCamera` or `ReplicatedFirst`) so the existing
-- per-Character capture never sees it. We auto-detect a candidate Model on
-- every tick: must have BaseParts + Motor6Ds + at least one MeshPart, must
-- NOT be anchored, must NOT share any BasePart with a player's Character
-- (so we don't accidentally grab someone's third-person body). The local
-- player's POV is the only one we'd ever see — other players' viewmodels
-- aren't replicated to us.
--
-- Viewmodel tracking uses a sentinel uid (negative) so it shares the
-- existing Tracker plumbing (lives, snapshot rows, rig.json) with players.
-- Importer recognizes the sentinel and routes those armatures to a
-- separate "Viewmodel" top-level collection.
-- ============================================================================
local VIEWMODEL_UID = -1  -- sentinel; player UserIds are always positive

-- Returns (verdict, reason_string) so we can both detect AND diagnose.
--
-- Two acceptance paths:
--   1. Name-priority: if the Model's name contains a viewmodel keyword
--      ("viewmodel", "viewmodelroot", "armmodel", "fpscamera", etc.), we
--      trust the name. Anchored parts and missing Motor6Ds are allowed
--      because games often ship the viewmodel as a template that gets
--      unanchored / welded at runtime when a weapon is equipped (Rivals
--      does this with `PlayerScripts.Assets.Misc.ViewModelRoot`).
--   2. Heuristic: a Model that has BaseParts + Motor6Ds + at least one
--      MeshPart, none anchored, no BaseParts shared with any player's
--      Character, no Humanoid, sensible name, sensible part count.
local _VM_NAME_KEYWORDS = {
    "viewmodel", "view_model", "viewmodelroot", "fpscamera", "armmodel",
    "armsmodel", "firstperson", "fpsrig", "fpsmodel",
}
local function _nameMatchesViewmodel(name)
    local lname = name:lower()
    for _, kw in ipairs(_VM_NAME_KEYWORDS) do
        if lname:find(kw, 1, true) then return true end
    end
    return false
end

local function _viewmodelVerdict(inst, playerBodySet)
    if not inst then return false, "nil" end
    if not inst:IsA("Model") then return false, "not Model" end
    -- Always reject Humanoid-bearing Models (those are characters / NPCs /
    -- emote dummies, never real FPS viewmodels).
    if inst:FindFirstChildOfClass("Humanoid") then
        return false, "has Humanoid (character/dummy, not a viewmodel)"
    end
    local lname = inst.Name:lower()
    if lname:find("dummy") or lname:find("preview")
            or lname:find("placeholder") then
        return false, "name suggests dummy/preview"
    end
    -- Count parts + flags regardless of which path accepts.
    local hasMotor6D, hasMeshPart, hasBasePart = false, false, false
    local anchored, sharedWithPlayer = false, false
    local nParts, nMesh, nMotor = 0, 0, 0
    for _, d in ipairs(inst:GetDescendants()) do
        if d:IsA("BasePart") then
            if playerBodySet[d] then sharedWithPlayer = true end
            if d.Anchored then anchored = true end
            hasBasePart = true; nParts = nParts + 1
            if d:IsA("MeshPart") then hasMeshPart = true; nMesh = nMesh + 1 end
        elseif d:IsA("Motor6D") then
            hasMotor6D = true; nMotor = nMotor + 1
        end
    end
    -- Hard rejects (apply to BOTH paths).
    if sharedWithPlayer then return false, "shares parts with a Player.Character" end
    if not hasBasePart then return false, "no BaseParts" end
    if nParts > 40 then
        return false, fmt("too many parts (%d > 40, looks like a full character)", nParts)
    end
    -- Path 1: name match. Skip the anchored / Motor6D / MeshPart checks
    -- because games often have the viewmodel start anchored and un-anchor
    -- it when the weapon equips.
    if _nameMatchesViewmodel(inst.Name) then
        return true, fmt("ok by name (parts=%d mesh=%d motor=%d anchored=%s)",
            nParts, nMesh, nMotor, tostring(anchored))
    end
    -- Path 2: strict heuristic.
    if anchored then return false, "has anchored part(s)" end
    if not hasMeshPart then return false, "no MeshPart" end
    if not hasMotor6D then return false, "no Motor6D" end
    return true, fmt("ok (parts=%d mesh=%d motor=%d)", nParts, nMesh, nMotor)
end

-- Recurse a small fixed depth through `root`. Calls visit(child, full_path)
-- for every Instance, stopping once visit returns true (used to short-circuit
-- when we find a viewmodel). Depth-limited so we don't walk an entire
-- character tree.
local function _walkLimited(root, maxDepth, visit, pathPrefix)
    if not root then return false end
    for _, child in ipairs(root:GetChildren()) do
        local fullPath = pathPrefix .. "." .. child.Name
        if visit(child, fullPath) then return true end
        if maxDepth > 0 then
            if _walkLimited(child, maxDepth - 1, visit, fullPath) then return true end
        end
    end
    return false
end

local _VM_SCAN_LOCATIONS = nil
local function _viewmodelScanLocations()
    if _VM_SCAN_LOCATIONS then return _VM_SCAN_LOCATIONS end
    local locs = {}
    locs[#locs + 1] = { name = "workspace.Camera",
        get = function() return workspace.CurrentCamera end, depth = 5 }
    locs[#locs + 1] = { name = "ReplicatedFirst",
        get = function()
            local ok, r = pcall(function() return game:GetService("ReplicatedFirst") end)
            return ok and r or nil
        end, depth = 3 }
    local lp = Players and Players.LocalPlayer
    if lp then
        locs[#locs + 1] = { name = "LocalPlayer.PlayerScripts",
            get = function() return lp:FindFirstChildOfClass("PlayerScripts") end,
            depth = 3 }
        locs[#locs + 1] = { name = "LocalPlayer.PlayerGui",
            get = function() return lp:FindFirstChildOfClass("PlayerGui") end,
            depth = 2 }
    end
    locs[#locs + 1] = { name = "workspace",
        get = function() return workspace end, depth = 1 }   -- top-level only
    _VM_SCAN_LOCATIONS = locs
    return locs
end

-- rejectedPaths (optional) is a table keyed by source-path string. Any
-- candidate whose path matches is skipped — used by the static-template
-- rejection in Tracker:snapshot so a sleeping storage rig (Rivals'
-- PlayerScripts.Assets.Misc.ViewModelRoot is the example we keep tripping
-- on) doesn't get re-picked tick after tick.
local function _findViewmodel(rejectedPaths)
    local playerBodySet = {}
    for _, p in ipairs(Players:GetPlayers()) do
        if p.Character then
            for _, d in ipairs(p.Character:GetDescendants()) do
                if d:IsA("BasePart") then playerBodySet[d] = true end
            end
        end
    end
    local foundModel, foundPath
    for _, loc in ipairs(_viewmodelScanLocations()) do
        local root = loc.get()
        _walkLimited(root, loc.depth, function(inst, fullPath)
            if inst:IsA("Model") then
                -- Rejection key MUST be inst:GetFullName() — that's what
                -- captureViewmodelRig stores as rig.sourcePath and what
                -- Tracker:snapshot adds to rejectedPaths when it verdicts
                -- a candidate as static. The old synthetic
                -- `loc.name + path` string never matched, so rejected
                -- templates kept getting re-locked on every tick.
                local key = inst:GetFullName()
                if rejectedPaths and rejectedPaths[key] then return end
                local ok = _viewmodelVerdict(inst, playerBodySet)
                if ok then
                    foundModel = inst
                    foundPath = loc.name .. fullPath:sub(#loc.name + 1, -1)
                    return true   -- stop walking
                end
            end
        end, loc.name)
        if foundModel then return foundModel, foundPath end
    end
    return nil, nil
end

-- One-shot diagnostic dump: list every Model under every scan location with
-- a short verdict line. Hugely helpful for "where does Rivals hide its
-- viewmodel" — the debug log immediately tells us the path and why each
-- candidate didn't qualify. Fires once per Tracker (one per loader execute)
-- via a flag passed in by the caller. Capped at ~30 Models total.
local function _viewmodelDiagnostic(debugLog, gate)
    if not debugLog or gate.done then return end
    gate.done = true
    local playerBodySet = {}
    for _, p in ipairs(Players:GetPlayers()) do
        if p.Character then
            for _, d in ipairs(p.Character:GetDescendants()) do
                if d:IsA("BasePart") then playerBodySet[d] = true end
            end
        end
    end
    debugLog("=== viewmodel scan diagnostic (1.19.1+) ===")
    local total = 0
    for _, loc in ipairs(_viewmodelScanLocations()) do
        local root = loc.get()
        if root then
            local hit = false
            _walkLimited(root, loc.depth, function(inst, fullPath)
                if inst:IsA("Model") and total < 30 then
                    hit = true; total = total + 1
                    local ok, why = _viewmodelVerdict(inst, playerBodySet)
                    debugLog(fmt("  %s  =>  %s", fullPath, why))
                    return ok    -- short-circuit if we hit a real candidate
                end
            end, loc.name)
            if not hit then
                debugLog(fmt("  %s: no Models in scan depth %d", loc.name, loc.depth))
            end
        else
            debugLog(fmt("  %s: container not found", loc.name))
        end
    end
    debugLog("=== end viewmodel scan diagnostic ===")
end

----------------------------------------------------------------
-- Joint graph, keyed on SLOT INDEX (ROCORDER/4, fix 5).
--
-- Until 2.0.0 a joint was {name, part0="RightLowerArm", part1="RightHand"} —
-- an identity keyed on Instance.Name, which LEVEL1_REGISTER A8 forbids and
-- TEST_RESULTS proved dead (Phantom Forces randomises names, including
-- `Workspace`). It was ALSO already broken on its own terms: the part list
-- de-duplicates names (`Handle`, `Handle_2`, ...) while the joint recorded the
-- raw name, so on any rig with a repeated part name the join silently pointed
-- at the wrong part.
--
-- `part0Slot` / `part1Slot` are the identity now: 0-based indices into this
-- revision's slot table, which is exactly what the frame columns are keyed on.
-- `part0` / `part1` are retained as DISPLAY strings and now carry the
-- de-duplicated slot name, so they agree with parts[].name for the first time.
-- A slot of -1 means the Motor6D points at something outside our slot table
-- (it happens — a Motor6D endpoint can live outside the character). That is
-- LOGGED, not silently papered over.
-- [2.5.0/JOINTS] Returns TWO parallel arrays: the serialisable joint records
-- (which go into `#J` and the `.rig.json`) and the live `Motor6D` Instances at
-- the same indices (which never leave memory — an Instance inside `rig.joints`
-- would make `HttpService:JSONEncode` throw at the first `#J`).
--
-- THE INDEX IS THE JOINT'S IDENTITY once joint columns exist, exactly as the
-- SLOT is a part's identity, so this function's walk order is no longer a free
-- choice. `GetDescendants()` order is not contracted, and this list is
-- RE-COLLECTED whenever parts are appended or a late joint graph arrives. Two
-- collections that disagree on order would redefine what index 5 means inside
-- one revision — which is D-B, in the joint index space, and it is the exact
-- defect this project spent ten rounds removing from the part stream. The
-- ordering is therefore imposed by `Tracker:_mergeJoints`, which keeps every
-- index a previous collection established and APPENDS anything new; this
-- function only has to be complete, not ordered.
local function collectJoints(container, refs, debugLog, uid)
    local slotOf, nameOf = {}, {}
    for i, r in ipairs(refs) do
        if r.inst then slotOf[r.inst] = i - 1; nameOf[r.inst] = r.name end
    end
    local joints, insts, unresolved = {}, {}, 0
    for _, dsc in ipairs(container:GetDescendants()) do
        if dsc:IsA("Motor6D") then
            local p0, p1 = dsc.Part0, dsc.Part1
            if p0 and p1 then
                local s0, s1 = slotOf[p0], slotOf[p1]
                if s0 == nil or s1 == nil then unresolved += 1 end
                joints[#joints + 1] = {
                    name      = dsc.Name,
                    part0Slot = s0 or -1,
                    part1Slot = s1 or -1,
                    part0     = nameOf[p0] or sanitizeName(p0.Name),
                    part1     = nameOf[p1] or sanitizeName(p1.Name),
                    c0        = { dsc.C0:GetComponents() },
                    c1        = { dsc.C1:GetComponents() },
                }
                insts[#insts + 1] = dsc
            end
        end
    end
    if unresolved > 0 and debugLog then
        debugLog(fmt("uid=%s %d of %d Motor6D endpoints are NOT tracked slots "
            .. "(recorded as slot -1)", tostring(uid), unresolved, #joints))
    end
    return joints, insts
end

local function captureViewmodelRig(vmodel)
    if not vmodel then return nil, nil end
    local rig = {
        userId      = VIEWMODEL_UID,
        name        = "Viewmodel",
        displayName = "POV",
        rigType     = "Viewmodel",
        parts       = {},
        joints      = {},
        isViewmodel = true,
        sourcePath  = vmodel:GetFullName(),
    }
    local refs = {}
    local used = {}
    local function uniqueName(raw)
        local nm = sanitizeName(raw)
        local cand, i = nm, 1
        while used[cand] do i = i + 1; cand = nm .. "_" .. i end
        used[cand] = true
        return cand
    end
    for _, desc in ipairs(vmodel:GetDescendants()) do
        if desc:IsA("BasePart") then
            -- Anchored parts kept: in name-matched viewmodels (Rivals
            -- ViewModelRoot etc.) the template ships with anchored parts
            -- that the game un-anchors at weapon equip. We want to capture
            -- them from the start so the armature has the right bone set.
            -- Their CFrame is still recorded each tick; if they stay
            -- anchored they simply never move, which is correct.
            local nm = uniqueName(desc.Name)
            rig.parts[#rig.parts + 1] = partInfo(desc, nm)
            refs[#refs + 1] = { name = nm, inst = desc }
        end
    end
    local _ji
    rig.joints, _ji = collectJoints(vmodel, refs, nil, VIEWMODEL_UID)
    -- [2.5.0/JOINTS] third return: the live Motor6D Instances, index-parallel
    -- to rig.joints. They must NOT go inside rig.joints — that table is
    -- JSONEncoded into `#J` and the .rig.json, and an Instance there throws.
    return rig, refs, _ji
end

local function captureRig(player)
    local char = player.Character
    if not char then return nil end
    local rig = {
        userId      = player.UserId,
        name        = player.Name,
        displayName = player.DisplayName,
        rigType     = "Custom",
        parts       = {},
        joints      = {},
    }
    local humanoid = char:FindFirstChildOfClass("Humanoid")
    if humanoid then
        if humanoid.RigType == Enum.HumanoidRigType.R15 then rig.rigType = "R15"
        elseif humanoid.RigType == Enum.HumanoidRigType.R6 then rig.rigType = "R6" end
    end

    -- classic clothing (wraps the blocky body via Roblox's UV template)
    local clothing = {}
    local shirt = char:FindFirstChildOfClass("Shirt")
    if shirt then
        local ok, t = pcall(function() return shirt.ShirtTemplate end)
        if ok and t and t ~= "" then clothing.shirt = t end
    end
    local pants = char:FindFirstChildOfClass("Pants")
    if pants then
        local ok, t = pcall(function() return pants.PantsTemplate end)
        if ok and t and t ~= "" then clothing.pants = t end
    end
    local tshirt = char:FindFirstChildOfClass("ShirtGraphic")
    if tshirt then
        local ok, t = pcall(function() return tshirt.Graphic end)
        if ok and t and t ~= "" then clothing.tshirt = t end
    end
    if next(clothing) then rig.clothing = clothing end

    local refs = {}
    local used = {}
    local function uniqueName(raw)
        local nm = sanitizeName(raw)
        local cand, i = nm, 1
        while used[cand] do i = i + 1; cand = nm .. "_" .. i end
        used[cand] = true
        return cand
    end

    local directSet = {}
    for _, child in ipairs(char:GetChildren()) do
        if child:IsA("BasePart") then
            directSet[child] = true
            local nm = uniqueName(child.Name)
            rig.parts[#rig.parts + 1] = partInfo(child, nm)
            refs[#refs + 1] = { name = nm, inst = child }
        end
    end
    for _, desc in ipairs(char:GetDescendants()) do
        if desc:IsA("BasePart") and not directSet[desc] then
            local nm = uniqueName(desc.Name)
            rig.parts[#rig.parts + 1] = partInfo(desc, nm)
            refs[#refs + 1] = { name = nm, inst = desc }
        end
    end

    -- Externally-welded parts: 3D clothing / cosmetics the GAME attaches to
    -- the player but parents OUTSIDE the Character (so the scans above miss
    -- them). GetConnectedParts(true) follows every rigid joint (Weld /
    -- WeldConstraint / Motor6D / Snap) from a body part to find the whole
    -- welded assembly. We keep parts that are (a) not already ours, (b) not
    -- another player's body, (c) not anchored (excludes the welded map), and
    -- cap the count so a stray weld to a vehicle/map can't pull in the world.
    -- These are captured as extra root parts; the importer animates them by
    -- their recorded world CFrame (same as the avatar's own MeshParts).
    do
        local rootPart = char:FindFirstChild("HumanoidRootPart")
            or (refs[1] and refs[1].inst)
        if rootPart and rootPart:IsA("BasePart") then
            local mine = {}
            for _, r in ipairs(refs) do if r.inst then mine[r.inst] = true end end
            local otherChar = {}
            for _, pl in ipairs(Players:GetPlayers()) do
                if pl ~= player and pl.Character then
                    for _, d in ipairs(pl.Character:GetDescendants()) do
                        if d:IsA("BasePart") then otherChar[d] = true end
                    end
                end
            end
            local okC, connected = pcall(function()
                return rootPart:GetConnectedParts(true)
            end)
            local added = 0
            if okC and type(connected) == "table" then
                for _, cp in ipairs(connected) do
                    if added >= 200 then break end
                    if cp:IsA("BasePart") and not mine[cp] and not otherChar[cp]
                        and not cp.Anchored then
                        local nm = uniqueName(cp.Name)
                        rig.parts[#rig.parts + 1] = partInfo(cp, nm)
                        refs[#refs + 1] = { name = nm, inst = cp }
                        mine[cp] = true
                        added = added + 1
                    end
                end
            end
            if added > 0 then
                rig.externalParts = added
                print(fmt("[ROCORDER] captured %d externally-welded part(s) for "
                    .. "%s (game-attached 3D clothing/cosmetics)", added, player.Name))
            end
        end
    end

    -- CharacterMesh overrides. Roblox's canonical way to replace the appearance
    -- of an R6 body part: a CharacterMesh Instance parented to the Character
    -- targets a BodyPart enum (Head / Torso / LeftArm / RightArm / LeftLeg /
    -- RightLeg) and supplies its own MeshId + BaseTextureId + OverlayTextureId.
    -- Games like Violence District use this to give blocky R6 avatars sculpted
    -- arms / legs / torso shapes. Without this capture we'd see the original
    -- Block parts (those are what we scan), miss the override, and import as
    -- boxes. CharacterMesh meshes also have UVs that follow the standard R6
    -- clothing template, so when a player wears a Shirt/Pants the shirt
    -- texture maps onto the sculpted body correctly — the importer prefers
    -- shirt/pants over BaseTextureId for body parts.
    local cmOverrides = collectCharacterMeshOverrides(char)
    local applied = applyCharacterMeshOverrides(rig.parts, cmOverrides)
    if applied > 0 then
        rig.characterMeshes = applied
        print(fmt("[ROCORDER] applied %d CharacterMesh override(s) for "
            .. "%s (game-replaced body part meshes)", applied, player.Name))
    end

    -- [2.5.0/JOINTS] third return: the live Motor6D Instances, index-parallel
    -- to rig.joints. They are deliberately NOT a field of `rig` — that table
    -- is JSONEncoded into `#J` and the .rig.json, and an Instance in it makes
    -- HttpService:JSONEncode throw on the first declaration drain.
    local _jointInsts
    rig.joints, _jointInsts = collectJoints(char, refs, nil, player.UserId)
    return rig, refs, _jointInsts
end

----------------------------------------------------------------
-- [2.4.0/SCANRADIUS]  THE CAPTURE ORIGIN — ONE definition, two consumers.
--
-- Until 2.4.0 the origin existed in exactly one place, `Tracker:snapshot`, and
-- the DISCOVERY side had no concept of it at all. That is the whole of defect
-- 3.11: a distance rule enforced at emit time only, over a subject set chosen
-- without reference to distance.
--
-- The reference is the CAMERA, falling back to the local character's
-- HumanoidRootPart. The survey took distance from the camera and that is the
-- right reference: culling is relative to what a shot can contain, and in a
-- first-person game the camera and the character diverge (the viewmodel layer
-- in this same file exists because of that divergence). Returns
-- `position, mode` where mode is "camera" | "character" | "none"; nil position
-- means UNREADABLE, and every consumer HOLDS rather than inventing a verdict.
local function _captureOrigin()
    local cam = workspace.CurrentCamera
    if cam then
        local okc, p = pcall(function() return cam.CFrame.Position end)
        if okc and p then return p, "camera" end
    end
    local lp = Players.LocalPlayer
    local char = lp and lp.Character
    if char then
        local r = char:FindFirstChild("HumanoidRootPart")
        if r and r:IsA("BasePart") then
            local okr, p = pcall(function() return r.Position end)
            if okr and p then return p, "character" end
        end
    end
    return nil, "none"
end

-- [2.4.0/SCANRADIUS]  Where a discovery CANDIDATE is, for the distance gate.
--
-- Deliberately NOT `Model:GetPivot()`. A Model with no BaseParts pivots at the
-- IDENTITY CFrame — the WORLD ORIGIN — so a part-less Model would measure as
-- 0 studs away and win every cap slot it competed for. Writing the world
-- origin for something whose position is unknown is the exact defect class the
-- /4 -> /3 bridge shipped (76,560 identity poses), and it is not being
-- reintroduced here in the one function whose whole job is to rank by
-- distance. A candidate with no readable part position returns nil, and nil
-- sorts LAST and is admitted rather than refused — held, not invented.
local function _anchorPos(inst)
    if inst == nil or inst.Parent == nil then return nil end
    local part = nil
    if inst:IsA("BasePart") then
        part = inst
    else
        local okp, pp = pcall(function() return inst.PrimaryPart end)
        if okp and pp then part = pp end
        if part == nil then
            local okf, f = pcall(function()
                return inst:FindFirstChildWhichIsA("BasePart", true)
            end)
            if okf then part = f end
        end
    end
    if part == nil then return nil end
    local okr, p = pcall(function() return part.Position end)
    if okr then return p end
    return nil
end

----------------------------------------------------------------
-- [2.3.0/DISCOVER]  THE DISCOVERY LAYER
--
-- Until 2.2.0 this file's ONLY entity sources were `Players:GetPlayers()` and
-- one viewmodel Model. `workspace:GetDescendants` appeared ZERO times in 8,583
-- lines. An NPC, a vehicle, a mount or a moving platform was structurally
-- invisible, so every scale number the project owns is a players-only LOWER
-- BOUND (REPLAY_STATUS.md 3.2).
--
-- A SUBJECT is found by WHAT MAKES IT A SUBJECT — a Humanoid, a Bone, a
-- VehicleSeat, a moving assembly — NEVER by where it sits in the tree. This is
-- not a style preference. The world survey's v1.0.0 classified only Models
-- parented directly to Workspace, found 6 rigs in a world holding 24
-- Humanoids, and reported a confident scope multiplier of exactly 1.00x:
-- "NPCs are free". MEASURED, and wrong. Subjects nest up to SIX levels deep
-- (survey/results/117398147513099_1786860257.json, crossCheck
-- .deepestSubjectDepth = 6).
--
-- The classifier below is the one in survey/ro3d_world_survey.luau v1.2.0,
-- which has been run against four real games. Two deliberate differences, both
-- because this one RECORDS instead of counting:
--   * a vehicle's unit is its ASSEMBLY, not its nearest Model ancestor. See
--     [2.3.0/VEHICLE].
--   * a subject over MAX_SUBJECT_PARTS is REFUSED AND COUNTED. See the
--     `oversize` counter, and the Brookhaven house in its comment.
--
-- SELF-BLINDNESS CHECK, carried from the survey because it is the reason the
-- survey's numbers are trustworthy: the scan counts Humanoids a second,
-- independent way and reports the difference. `stats.humanoids` vs
-- `stats.rigsResolved` goes into the header, the meta sidecar and the debug
-- log. Jailbreak MEASURED 38 Humanoids and 20 resolvable rigs — that gap is
-- StreamingEnabled, and a recorder that silently recorded 20 would be lying by
-- omission. See [2.3.0/STREAM].
----------------------------------------------------------------
local Subjects = {}

-- uids for discovered subjects. Player UserIds are positive; VIEWMODEL_UID is
-- -1. Subjects take -1000 and down, so no allocation can ever collide with a
-- player, with the viewmodel, or with a /3 recording's column keys.
local SUBJECT_UID_BASE = -1000
local DISCOVER_CHUNK   = 2000   -- instances per yield, same as the survey

-- Instances that are part of a player's Character right now. A player is
-- ALWAYS its own entity, so nothing here may be swept into a subject: doing so
-- would put the same part in two slot tables under two uids, and — worse —
-- would CHANGE a vehicle's slot table the moment somebody sat in it, which is
-- D-B, the exact defect 2.2.0 exists to fix.
local function _playerPartSet()
    local set, chars = {}, {}
    for _, p in ipairs(Players:GetPlayers()) do
        local c = p.Character
        if c then
            chars[c] = p
            for _, d in ipairs(c:GetDescendants()) do
                if d:IsA("BasePart") then set[d] = true end
            end
        end
    end
    return set, chars
end

-- [2.3.0/VEHICLE]  Assembly grouping.
--
-- Roblox's `AssemblyRootPart` groups everything rigidly welded together, which
-- is exactly the unit a vehicle or a moving platform IS. The survey used the
-- nearest Model ancestor instead and it FRAGMENTED every car: MEASURED in
-- Brookhaven, 32 "vehicle" subjects totalling 245 parts (7.66 mean) with names
-- like `Seats` (2-20 parts, 0 MeshParts), `Body` (26), `LeftMotorCycle` (6).
-- Those are sub-Models of one car, not cars. Reading them as vehicles would
-- have imported a fleet of disembodied seat clusters.
--
-- IDENTITY IS KEYED ON THE SEED INSTANCE, NEVER ON AssemblyRootPart.
-- `AssemblyRootPart` is a RUNTIME property: it changes the moment a player
-- sits down, because the SeatWeld joins the character into the assembly and
-- the engine re-picks the root. Keying identity on it would rename the vehicle
-- mid-recording. The seed is the VehicleSeat (or, for a seat-less assembly,
-- the part the scan first met), and it does not move.
-- Returns kept, truncated, total. `total` is the TRUE size of the assembly,
-- counted to completion even past `cap`.
--
-- Why total is counted rather than stopped at the cap: the first run of
-- recorder_v2/verify_capture_layer.py caught this version reporting a
-- 200-part subject as "129 parts" — the cap plus one — in the very message
-- whose job is to tell a user how far over budget the thing was. A refusal
-- that understates what it refused is a refusal nobody can act on, and on
-- Brookhaven's real 1,567-part house it would have read as a near miss.
-- Counting to completion is nearly free: GetConnectedParts / GetDescendants
-- has already materialised the whole list by the time we look at it.
local function _assemblyParts(seed, excludeSet, cap)
    local out, seen = {}, {}
    local total = 0
    local ok, connected = pcall(function()
        return seed:GetConnectedParts(true)   -- follows every rigid joint
    end)
    local list = (ok and type(connected) == "table") and connected or { seed }
    -- `seed` itself is included by GetConnectedParts, but only when it has at
    -- least one joint; add it explicitly so a lone part is still a subject.
    if not seen[seed] and seed:IsA("BasePart") then
        seen[seed] = true; total = 1; out[1] = seed
    end
    for _, p in ipairs(list) do
        if p:IsA("BasePart") and not seen[p] and not excludeSet[p] then
            seen[p] = true
            total += 1
            if #out < cap then out[#out + 1] = p end
        end
    end
    return out, (total > #out), total
end

-- Classify one candidate. Returns kind, anchorModel — or nil when the thing is
-- not a subject. `kind` is one of "rig" | "skinned" | "vehicle" | "assembly".
-- [2.3.0/VEHICLE] — the "vehicle" verdict and its seat list are produced here.
function Subjects.classify(inst)
    if inst == nil then return nil end
    local cls = inst.ClassName
    if cls == "Humanoid" then
        return "rig", inst.Parent
    elseif cls == "Bone" then
        -- A Bone's ancestor BasePart is what actually gets skinned; the Model
        -- around it is the subject when there is one.
        local owner = inst:FindFirstAncestorWhichIsA("BasePart")
        if not owner then return nil end
        return "skinned", (owner:FindFirstAncestorOfClass("Model") or owner)
    elseif cls == "VehicleSeat" then
        return "vehicle", inst
    end
    return nil
end

-- ONE full pass over the world. Runs inside a coroutine and yields every
-- DISCOVER_CHUNK instances, so it never lands inside a sample. Returns a list
-- of candidate descriptors and a stats table; it does NOT touch the Tracker.
--
-- `prevPos` maps a seed Instance -> its position at the previous pass, which is
-- how a moving assembly is told from scenery without a second timed pass.
--
-- [2.4.0/SCANRADIUS]  `ctx` is optional: { origin = Vector3 | false | nil }.
--   nil    -> read the live capture origin with _captureOrigin()
--   Vector3-> use this origin (the offline harness injects one; headless
--             Studio has no CurrentCamera and no LocalPlayer, so without the
--             injection every radius arm would silently test the
--             origin-unreadable path instead and pass for the wrong reason)
--   false  -> force "unreadable", which is a case with its own behaviour
function Subjects.scan(cfg, prevPos, yieldFn, ctx)
    local kinds = cfg.SUBJECT_KINDS or "Rigs+Vehicles"
    local wantVehicles  = kinds ~= "Rigs"
    local wantAssemblies = kinds == "Rigs+Vehicles+Assemblies"
    local maxParts = math.max(8, cfg.MAX_SUBJECT_PARTS or 128)

    -- ------------------------------------------------------------------
    -- [2.5.2/SCANCOST]  SEPARATE THE SCAN'S CPU FROM ITS WAITING.
    --
    -- THE DEFECT THIS CLOSES IS A MEASUREMENT DEFECT, NOT A PERFORMANCE ONE.
    -- `Tracker:discoverTick` reports `scanMs = (os.clock() - t0) * 1000` around
    -- a call to THIS function that yields `task.wait()` every DISCOVER_CHUNK
    -- instances. `task.wait()` resumes on the next Heartbeat, so every yield
    -- adds ONE WHOLE RENDERED FRAME to that number. `lastScanMs` is therefore
    -- WALL CLOCK ACROSS DELIBERATE FRAME WAITS and it has always been read as
    -- if it were CPU -- as "a quarter-second freeze every three seconds".
    --
    -- MEASURED, from the user's own six live Brookhaven #H series and NOT from
    -- this file: `lastScanMs / (one heartbeat period)` is CONSTANT within a
    -- session to about +/-5% while the heartbeat period itself moves 15%, and
    -- the constant is the yield count. 21-35-13: period 71.9..82.7 ms,
    -- lastScanMs 2312..2855 ms, ratio 31.0..34.6 over 27 health ticks. A scan
    -- with a large fixed CPU cost cannot produce a constant ratio; one whose
    -- cost is `yields x frame period` produces exactly that. Corroboration
    -- from a second, independent instrument in the same files: the recorder's
    -- own heartbeat-stall detector (`gap > 0.15 s`) counted ZERO stalls across
    -- 20-36-30 (34 scans, 0 padded ticks, 104 s), 21-13-45 (23 scans at
    -- lastScanMs ~1650) and 21-35-13 (45 scans at ~2600) -- and it is proven
    -- live, because it fired once each in 20-21-47 and 21-09-45.
    --
    -- So the fields below exist to make the two numbers impossible to confuse.
    -- `cpuMs` is the only one that can stall a frame. `msYield` is the part
    -- that is the scan being POLITE. They are reported side by side, always,
    -- because a cost breakdown that omits a term gets read as a total.
    -- Reasoning and the design position: evidence/replay/DISCOVERY_COST.md.
    -- ------------------------------------------------------------------
    local _clk = os.clock
    local _scanT0 = _clk()
    local _yieldMs = 0
    local _yieldN = 0
    local _rawYield = yieldFn
    -- Wrapped rather than replaced: the CALLER still decides how to yield
    -- (`discoverTick` passes task.wait, the offline harness passes nil), this
    -- only times whatever it was given.
    local _yield = _rawYield and function()
        local _t = _clk()
        _rawYield()
        _yieldMs += (_clk() - _t) * 1000
        _yieldN += 1
    end or nil

    -- [2.4.0/SCANRADIUS]  THE DISTANCE GATE, and why it is the LEAVE radius.
    --
    -- The scan is a PRE-FILTER, not the scope decision. `Tracker:_radiusVerdict`
    -- owns enter-at-R / leave-at-R*H, and it measures from the subject's first
    -- LIVE PART (`_liveAnchor`) while this measures from the anchor's first
    -- readable part — the two points can differ by the subject's own extent.
    -- So this gate is deliberately the LOOSER of the two: admit everything
    -- inside R*H and let the emit gate decide. A pre-filter tighter than the
    -- rule it feeds would starve that rule, and the failure would look exactly
    -- like the defect being fixed here.
    local originExplicit = ctx ~= nil and ctx.origin ~= nil
    local origin, originMode
    if originExplicit then
        origin = ctx.origin or nil            -- `false` means "force unreadable"
        originMode = origin and "injected" or "none"
    else
        origin, originMode = _captureOrigin()
    end
    local R = math.max(1, cfg.CAPTURE_RADIUS or 300)
    local H = math.max(1.0, cfg.RADIUS_HYSTERESIS or 1.2)
    local scanRadius = R * H

    local _tPS = _clk()
    local playerParts, playerChars = _playerPartSet()
    local _msPlayerSet = (_clk() - _tPS) * 1000
    local stats = {
        instances = 0, baseParts = 0,
        humanoids = 0, bones = 0, vehicleSeats = 0, motor6ds = 0,
        humanoidsNonPlayer = 0, humanoidsNoParent = 0,
        rigsResolved = 0, rigsUnresolved = 0,
        rigsEmpty = 0, rigsOversize = 0,
        oversize = 0, oversizeMaxParts = 0, oversizeWorst = nil,
        vehiclesFound = 0, assembliesFound = 0, skinnedFound = 0,
        playerCharacters = 0, truncatedAssemblies = 0,
        -- [2.4.0/SCANRADIUS] the radius gate reports itself, always, so a file
        -- whose subject list looks thin says WHY on its own header.
        radiusStuds = R, scanRadiusStuds = scanRadius,
        originMode = originMode, originReadable = origin ~= nil,
        anchorsFound = 0, outOfRadius = 0, rigsOutOfRadius = 0,
        anchorPosUnknown = 0,
        nearestRejectedStuds = nil, farthestKeptStuds = nil,
        -- [2.5.2/SCANCOST] the cost breakdown. Initialised HERE, in the table
        -- literal, so a scan that dies early still reports the phases it did
        -- reach instead of reporting nothing and being read as free. Same
        -- reasoning as the radius fields six lines up.
        msPlayerSet = _msPlayerSet, msGetDesc = 0, msClassify = 0,
        msAssembly = 0, msAnchors = 0, msSort = 0,
        msYield = 0, cpuMs = 0, wallMs = 0, yields = 0,
    }
    for _ in pairs(playerChars) do stats.playerCharacters += 1 end

    local descendants
    do
        -- [2.5.2/SCANCOST] THE ONE CALL IN THIS FUNCTION THAT CANNOT BE
        -- CHUNKED. Everything below it is a loop and a loop can yield; this
        -- materialises a table with one entry per Instance in the workspace,
        -- inside a single resumption, and no chunk size can break it up. It is
        -- the whole of the scan's irreducible per-frame cost and the only
        -- reason to replace the periodic walk with DescendantAdded /
        -- DescendantRemoving. Timed on its own so the claim is a number.
        local _tGD = _clk()
        local ok, d = pcall(function() return workspace:GetDescendants() end)
        stats.msGetDesc = (_clk() - _tGD) * 1000
        if not ok or type(d) ~= "table" then
            stats.scanFailed = true
            stats.wallMs = (_clk() - _scanT0) * 1000
            stats.cpuMs  = stats.wallMs - _yieldMs
            stats.msYield = _yieldMs
            stats.yields = _yieldN
            return {}, stats
        end
        descendants = d
    end

    local anchors, seedOf = {}, {}   -- candidate model/part -> kind
    local unanchored = {}
    local n = 0
    local _tCls, _yCls = _clk(), _yieldMs
    for _, d in ipairs(descendants) do
        n += 1
        stats.instances += 1
        local cls = d.ClassName
        -- ONE classifier. The counting below is bookkeeping; the VERDICT comes
        -- from Subjects.classify so there is a single place that decides what
        -- a subject is, and the offline harness can drive that place directly.
        local kind, target = Subjects.classify(d)
        if d:IsA("BasePart") then
            stats.baseParts += 1
            if cls == "VehicleSeat" then stats.vehicleSeats += 1 end
            if wantAssemblies and not d.Anchored and not playerParts[d] then
                unanchored[#unanchored + 1] = d
            end
        elseif cls == "Humanoid" then
            stats.humanoids += 1
        elseif cls == "Bone" then
            stats.bones += 1
        elseif cls == "Motor6D" then
            stats.motor6ds += 1
        end

        if kind == "rig" then
            if target == nil then
                stats.humanoidsNoParent += 1
            elseif playerChars[target] then
                -- counted, but a player is never a DISCOVERED subject
            else
                if anchors[target] == nil then
                    anchors[target] = "rig"
                    stats.humanoidsNonPlayer += 1
                end
                seedOf[target] = target
            end
        elseif kind == "skinned" then
            if target and not playerParts[target] and not playerChars[target] then
                if anchors[target] == nil then anchors[target] = "skinned" end
                seedOf[target] = target
            end
        elseif kind == "vehicle" and wantVehicles then
            if not playerParts[target] then
                anchors[target] = "vehicle"; seedOf[target] = target
            end
        end
        if n % DISCOVER_CHUNK == 0 and _yield then _yield() end
    end
    -- CPU only: the waiting this loop did is subtracted back out.
    stats.msClassify = (_clk() - _tCls) * 1000 - (_yieldMs - _yCls)

    -- Loose moving assemblies: only when asked for, and only when the thing
    -- actually MOVED since the previous pass. Scenery welded into an assembly
    -- is the overwhelming majority and recording it is pure cost.
    local _tAsm, _yAsm = _clk(), _yieldMs
    if wantAssemblies then
        local roots = {}
        for _, p in ipairs(unanchored) do
            local ok, r = pcall(function() return p.AssemblyRootPart end)
            if ok and r and not playerParts[r] and anchors[r] == nil then
                roots[r] = true
            end
        end
        for r in pairs(roots) do
            local was = prevPos and prevPos[r]
            local okp, pos = pcall(function() return r.Position end)
            if okp and pos and was and (pos - was).Magnitude > 0.15 then
                if r:FindFirstAncestorOfClass("Model") == nil
                   or anchors[r:FindFirstAncestorOfClass("Model")] == nil then
                    anchors[r] = "assembly"; seedOf[r] = r
                end
            end
        end
    end

    stats.msAssembly = (_clk() - _tAsm) * 1000 - (_yieldMs - _yAsm)

    -- Turn each anchor into a concrete candidate with a real part list.
    --
    -- [2.5.2/SCANCOST] THIS LOOP DOES NOT YIELD, AT ALL, AND IT IS THE ONE
    -- PLACE IN THE SCAN THAT CALLS GetDescendants / GetConnectedParts PER
    -- CANDIDATE. It is bounded by ANCHOR COUNT, not by world size (Brookhaven,
    -- MEASURED from #H: 25..37 anchors), and the radius gate above rejects
    -- most of them before the part walk -- so it is small today. It is timed
    -- rather than assumed, because "small today" is how the last three
    -- performance claims in this file started. No yield is ADDED here by this
    -- patch: this pass measures the shipped code, it does not change it.
    local _tAnc, _yAnc = _clk(), _yieldMs
    local out = {}
    for a, kind in pairs(anchors) do
        local seed = seedOf[a] or a
        stats.anchorsFound += 1

        -- [2.4.0/SCANRADIUS]  THE GATE, before the expensive part walk.
        -- Placed here on purpose: rejecting at the anchor skips `GetDescendants`
        -- / `GetConnectedParts` for everything outside the radius, so the cost
        -- of the scan tracks what the shot can contain rather than the map.
        local dist = nil
        local admitted = true
        if origin == nil then
            -- HOLD, do not invent. Identical rule to _radiusVerdict's, and it
            -- is loud: stats.originReadable is false in the header.
        else
            local apos = _anchorPos(a)
            if apos == nil then
                -- Position unknown is a DIFFERENT FACT from far away. Admit it
                -- and count it; nil sorts last, so it can never displace a
                -- candidate whose distance was actually measured.
                stats.anchorPosUnknown += 1
            else
                dist = (apos - origin).Magnitude
                if dist > scanRadius then admitted = false end
            end
        end
        if not admitted then
            stats.outOfRadius += 1
            if kind == "rig" then stats.rigsOutOfRadius += 1 end
            if stats.nearestRejectedStuds == nil
               or dist < stats.nearestRejectedStuds then
                stats.nearestRejectedStuds = dist
            end
            continue
        end
        if dist ~= nil and (stats.farthestKeptStuds == nil
                            or dist > stats.farthestKeptStuds) then
            stats.farthestKeptStuds = dist
        end

        local parts, truncated, total
        if kind == "vehicle" or kind == "assembly" then
            -- The ASSEMBLY is the unit. Player parts are excluded so a sat-in
            -- vehicle keeps the slot table it was declared with.
            parts, truncated, total =
                _assemblyParts(seed, playerParts, maxParts + 1)
            if truncated then stats.truncatedAssemblies += 1 end
        else
            parts, total = {}, 0
            local okd, descs = pcall(function() return a:GetDescendants() end)
            if okd and type(descs) == "table" then
                for _, x in ipairs(descs) do
                    if x:IsA("BasePart") and not playerParts[x] then
                        total += 1
                        -- Keep only up to the budget + 1 (enough to KNOW it is
                        -- over) but keep COUNTING, so the refusal below can
                        -- state the real size instead of the cap.
                        if #parts <= maxParts then parts[#parts + 1] = x end
                    end
                end
            end
            if a:IsA("BasePart") and #parts == 0 then
                parts[1] = a; total = 1
            end
        end

        if #parts == 0 then
            if kind == "rig" then stats.rigsEmpty += 1 end
        elseif total > maxParts then
            -- REFUSED AND COUNTED, never truncated into a plausible-looking
            -- fragment. MEASURED reason, Brookhaven: `milkcupcakesuWuHouse` is
            -- a HOUSE with a Humanoid parented inside it — 1,567 BaseParts,
            -- 67% of everything within 1,000 studs of the camera, discovered
            -- as a "rig" by exactly the Humanoid-anchored rule above. The
            -- largest legitimate subject across four games was 61 parts.
            stats.oversize += 1
            if total > stats.oversizeMaxParts then
                stats.oversizeMaxParts = total
                local okn, nm = pcall(function() return a:GetFullName() end)
                stats.oversizeWorst = okn and nm or tostring(a)
            end
            if kind == "rig" then stats.rigsOversize += 1 end
        else
            if kind == "rig" then stats.rigsResolved += 1
            elseif kind == "vehicle" then stats.vehiclesFound += 1
            elseif kind == "skinned" then stats.skinnedFound += 1
            elseif kind == "assembly" then stats.assembliesFound += 1 end
            local seats = nil
            if kind == "vehicle" then
                seats = {}
                for i, p in ipairs(parts) do
                    if p.ClassName == "VehicleSeat" or p.ClassName == "Seat" then
                        seats[#seats + 1] = { inst = p, slot = i - 1 }
                    end
                end
            end
            local okn, full = pcall(function() return a:GetFullName() end)
            out[#out + 1] = {
                seed = seed, anchor = a, kind = kind,
                parts = parts, seats = seats,
                dist = dist,
                name = sanitizeName(a.Name),
                path = okn and full or tostring(a.Name),
            }
        end
    end

    -- [2.4.0/NEARFIRST]  ORDER THE RESULT BY DISTANCE, DETERMINISTICALLY.
    --
    -- `pairs(anchors)` above walks a hash table keyed on Instance POINTERS, so
    -- until 2.4.0 the candidate order — and therefore which subjects survived
    -- MAX_SUBJECTS — was address order, which is neither distance nor stable
    -- between two runs of the same world. Sorting here means the cap that runs
    -- downstream cannot discard the nearest subject even if somebody later
    -- rewrites that cap without reading this comment.
    -- Ties break on `path`, not on iteration order, so two passes over an
    -- unchanged world return the identical list. A candidate with no readable
    -- position (dist == nil) sorts LAST: unknown must never outrank measured.
    stats.msAnchors = (_clk() - _tAnc) * 1000 - (_yieldMs - _yAnc)
    local _tSort = _clk()
    table.sort(out, function(x, y)
        local dx = x.dist or math.huge
        local dy = y.dist or math.huge
        if dx ~= dy then return dx < dy end
        return tostring(x.path) < tostring(y.path)
    end)
    stats.msSort = (_clk() - _tSort) * 1000
    stats.candidates = #out

    -- RECONCILIATION, not a guess. Every non-player Humanoid the world reports
    -- must end up in exactly one bucket, and the leftover is what this client
    -- could not resolve — almost always because the server never replicated
    -- the character (StreamingEnabled). MEASURED, Jailbreak: 38 Humanoids,
    -- 10 of 19 players' characters visible, 20 resolvable rigs. A recorder
    -- that silently recorded 20 and said nothing would be lying by omission.
    --
    -- 2.4.0: `rigsOutOfRadius` joins the buckets. It has to — a rig refused by
    -- the radius gate is accounted for, not unresolved, and without the term
    -- `rigsReconcile` would read FALSE in every world with an NPC past the
    -- boundary. A blindness detector that fires on the normal case gets
    -- ignored, which is the same end state as not having one.
    stats.rigsUnresolved = math.max(0,
        stats.humanoidsNonPlayer - stats.rigsResolved
        - stats.rigsOutOfRadius)
    stats.rigsAccountedFor = stats.rigsResolved + stats.rigsEmpty
                           + stats.rigsOversize + stats.rigsOutOfRadius
    -- Loud when the buckets do not add up: an instrument that cannot detect
    -- its own blindness is worse than no instrument.
    stats.rigsReconcile = (stats.rigsAccountedFor == stats.humanoidsNonPlayer)

    -- [2.5.2/SCANCOST]  THE TWO NUMBERS, SIDE BY SIDE.
    -- `wallMs` is what `discoverTick` has always reported as `lastScanMs`.
    -- `cpuMs` is the part of it that could ever have stalled a frame. The
    -- phases sum to cpuMs up to the loop overhead between them, and the
    -- residual is left VISIBLE (nothing here is normalised to make the terms
    -- add up) so a term that goes missing shows as a gap instead of being
    -- absorbed into its neighbours.
    stats.msYield = _yieldMs
    stats.yields  = _yieldN
    stats.wallMs  = (_clk() - _scanT0) * 1000
    stats.cpuMs   = stats.wallMs - _yieldMs
    return out, stats
end

-- [2.4.0/NEARFIRST]  THE SUBJECT CAP, ORDERED BY DISTANCE.
--
-- THE DEFECT THIS REPLACES, MEASURED (REPLAY_STATUS.md 3.11): `applyDiscovery`
-- walked `ipairs(cands)` where `cands` came out of `pairs(anchors)` — hash
-- order over Instance pointers — and cut at MAX_SUBJECTS. In a probe world
-- with 4 NPCs at ~50 studs and 60 at ~5,000, MAX_SUBJECTS=4, the recorder
-- tracked and DECLARED four subjects 5,000 studs away and recorded NONE of the
-- four next to the camera, identically on three consecutive runs. The
-- MAX_SUBJECTS setting text has said "the nearest win" since 2.3.0. It did not
-- describe the code. A cap that discards the nearest subject is worse than no
-- cap, because it is silent and it looks like a policy.
--
-- Three rules, in this order:
--   1. ALREADY TRACKED WINS. A subject with a live entry keeps its place
--      regardless of the cap. Evicting it would retire the entry, and scope is
--      explicitly NOT a lifecycle event (same-slot-on-return, [2.3.0/RADIUS]).
--      It still CONSUMES budget, so no NEWCOMER is admitted while tracked
--      subjects have filled it.
--      *** MAX_SUBJECTS IS A CEILING ON NEWCOMERS, NOT ON THE ADMITTED SET.
--      This comment said "the cap remains a real ceiling" and that is false.
--      MEASURED 2026-08-17 by running THIS function, extracted by text, in a
--      Lua VM: MAX_SUBJECTS=3 with 5 tracked candidates admits 5; MAX=64 with
--      70 tracked admits 70; MAX=0 with 4 tracked admits 4. Pass 1 below has
--      no `n < maxSubjects` test, by design — adding one would evict, and
--      evicting is the thing rule 1 exists to forbid.
--      REJECTED, and why: making the cap absolute by refusing tracked
--      subjects. It would retire live entries on a budget event, which breaks
--      same-slot-on-return and hands the importer two armatures for one NPC —
--      a worse defect than exceeding a soft cap. The number the user sets
--      therefore bounds how many subjects can START being tracked at once, and
--      the admitted set falls back to it as subjects leave. Anything reading
--      MAX_SUBJECTS as a hard memory or frame-time bound is reading it wrong,
--      which is why this now says so instead of the opposite.
--   2. OUTSIDE THE ENTER RADIUS AND NOT YET TRACKED -> DEFERRED, not declared.
--      `Subjects.scan` admits out to R*H so a tracked subject in the hysteresis
--      band stays a candidate; a NEW one is only worth an `#E`/`#P`/`#J` and an
--      asset enqueue once it is genuinely in scope. This also closes 3.14 —
--      a subject can no longer be declared and then sit at zero columns with
--      nothing in the stream saying why, because it is not declared until the
--      tick it enters.
--   3. OTHERWISE NEAREST FIRST, until MAX_SUBJECTS.
--
-- Refusals are COUNTED and the nearest one's distance is kept, so the debug
-- log and `#H` can say "I refused something 45 studs away" instead of going
-- quiet. Pure function of its arguments: the offline harness drives this
-- exact function rather than a copy of the rule.
function Subjects.rank(cands, cfg, isTracked)
    local maxSubjects = math.max(0, cfg.MAX_SUBJECTS or 64)
    local R = math.max(1, cfg.CAPTURE_RADIUS or 300)
    local ordered = {}
    for i, c in ipairs(cands) do ordered[i] = c end
    -- Re-sorted here even though Subjects.scan already sorted. It is O(n log n)
    -- on a list of tens and it makes the guarantee LOCAL: this function cannot
    -- be made to discard the nearest subject by a change somewhere else.
    table.sort(ordered, function(x, y)
        local dx = x.dist or math.huge
        local dy = y.dist or math.huge
        if dx ~= dy then return dx < dy end
        return tostring(x.path) < tostring(y.path)
    end)
    local admit = {}
    local stats = {
        considered = #ordered, admitted = 0, capped = 0, deferred = 0,
        tracked = 0, maxSubjects = maxSubjects, enterRadiusStuds = R,
        cappedNearestStuds = nil, admittedFarthestStuds = nil,
        deferredNearestStuds = nil,
    }
    -- TWO PASSES, and the order is the whole point.
    --
    -- Pass 1 reserves budget for candidates that ALREADY HAVE AN ENTRY. They
    -- cannot be refused: refusing one would mean retiring it, and scope is not
    -- a lifecycle event ([2.3.0/RADIUS], same-slot-on-return). Counting them
    -- first is what makes the cap MEAN something for newcomers — a single pass
    -- in distance order admits a nearer newcomer and THEN admits the
    -- unevictable tracked subject on top of it, so the budget the user set is
    -- spent on an arrival that a subject already in the file then exceeds.
    -- It does NOT make the cap absolute: `n` starts at the tracked count and
    -- there is deliberately no `n < maxSubjects` test in pass 1, so the
    -- admitted set can exceed maxSubjects by exactly the number of tracked
    -- subjects over it. See rule 1 above for the measurement and for the
    -- alternative that was rejected.
    -- MEASURED by verify_capture_layer.py ARM 9 on the single-pass version:
    -- MAX_SUBJECTS=1 with one tracked subject at 250 studs and one newcomer at
    -- 5 admitted BOTH.
    --
    -- The consequence is stated rather than hidden: a farther tracked subject
    -- CAN lock out a nearer newcomer, and there is no way around that which
    -- does not break identity. So the newcomer is counted into `capped` with
    -- its distance, and `Tracker:applyDiscovery` prints it.
    local n = 0
    local newcomers = {}
    for _, c in ipairs(ordered) do
        local known = isTracked ~= nil and isTracked(c) or false
        if known then
            n += 1
            stats.tracked += 1
            admit[#admit + 1] = c
        else
            newcomers[#newcomers + 1] = c
        end
    end
    for _, c in ipairs(newcomers) do
        if c.dist ~= nil and c.dist > R then
            stats.deferred += 1
            if stats.deferredNearestStuds == nil
               or c.dist < stats.deferredNearestStuds then
                stats.deferredNearestStuds = c.dist
            end
        elseif n >= maxSubjects then
            stats.capped += 1
            if c.dist ~= nil and (stats.cappedNearestStuds == nil
                                  or c.dist < stats.cappedNearestStuds) then
                stats.cappedNearestStuds = c.dist
            end
        else
            n += 1
            admit[#admit + 1] = c
        end
    end
    stats.admitted = #admit
    for _, c in ipairs(admit) do
        if c.dist ~= nil and (stats.admittedFarthestStuds == nil
                              or c.dist > stats.admittedFarthestStuds) then
            stats.admittedFarthestStuds = c.dist
        end
    end
    return admit, stats
end

-- Build the rig payload for a discovered subject. Deliberately the same shape
-- `captureRig` returns, so every downstream consumer (declarations, spans,
-- rigData, the importer) treats a subject exactly like a player.
function Subjects.captureRig(cand, uid)
    local rig = {
        userId      = uid,
        name        = cand.name,
        displayName = cand.name,
        rigType     = (cand.kind == "vehicle" and "Vehicle")
                   or (cand.kind == "skinned" and "Skinned")
                   or (cand.kind == "assembly" and "Assembly")
                   or "NPC",
        subjectKind = cand.kind,
        parts       = {},
        joints      = {},
        sourcePath  = cand.path,
    }
    local refs, used = {}, {}
    local function uniqueName(raw)
        local nm = sanitizeName(raw)
        local c, i = nm, 1
        while used[c] do i = i + 1; c = nm .. "_" .. i end
        used[c] = true
        return c
    end
    for _, p in ipairs(cand.parts) do
        local nm = uniqueName(p.Name)
        rig.parts[#rig.parts + 1] = partInfo(p, nm)
        refs[#refs + 1] = { name = nm, inst = p }
    end
    -- [2.5.0/JOINTS] Until 2.4.x joints were captured for the SIDECAR only and
    -- no joint POSE reached any frame. With CAPTURE_JOINTS on, this same graph
    -- is the index space for the frame's joint columns, so the Instances come
    -- back with it.
    local jointRoot = (cand.anchor:IsA("Model") and cand.anchor) or nil
    local _ji
    if jointRoot then
        rig.joints, _ji = collectJoints(jointRoot, refs, nil, uid)
    end
    return rig, refs, _ji
end

-- [2.3.0/STREAM]  What the client could actually SEE when this file was made.
--
-- A client-side recorder cannot record what the server never replicated, and
-- until now nothing on disk said whether that had happened. MEASURED in
-- Jailbreak (survey/results/606849621_1786860511.json): StreamingEnabled is
-- true, the server holds 19 players, the client sees 10 characters, the world
-- reports 38 Humanoids and only 20 rigs resolve. Every parts-per-frame number
-- taken in that game is therefore a statement about the CLIENT, not the game,
-- and the file has to say so or the next reader will not know.
--
-- Written into the .rec header (`streaming`), into .meta.json, and echoed to
-- the debug log at Start. `scanStats` is the most recent Subjects.scan result,
-- or nil when discovery is off.
-- [2.4.1/STREAMHONEST]  The client's graphics quality, stamped not adjusted.
-- Same honesty rule as the streaming properties: every key is present, and an
-- unreadable one says so.  Reads copied from the probe that was actually run in
-- a live Jailbreak client (RO3D Bundle/evidence/probes/probe_streaming.luau
-- :336-339), so these are the accessors MEASURED to work there, not guesses.
--
-- Declared here, above its first use, ON PURPOSE: a `local` referenced from a
-- function defined earlier in the file is a plain global read and would be nil
-- at call time, which is precisely the "code that is right, wrapped in
-- bookkeeping that is wrong" shape this project keeps paying for.
local STREAM_UNREADABLE = "unreadable-from-client"
local function _clientGraphics()
    local function g(fn, fallback)
        local ok, v = pcall(fn)
        if ok and v ~= nil then return v end
        return fallback
    end
    local ugs = g(function()
        return UserSettings():GetService("UserGameSettings") end, nil)
    if not ugs then
        return { available = false, note = "UserGameSettings not reachable" }
    end
    local saved = tostring(g(function()
        return ugs.SavedQualityLevel end, STREAM_UNREADABLE))
    return {
        available           = true,
        savedQualityLevel   = saved,
        graphicsQualityLevel = g(function()
            return ugs.GraphicsQualityLevel end, STREAM_UNREADABLE),
        isUsingAutoQuality  = (saved:find("Automatic") ~= nil),
        masterQualityRender = tostring(g(function()
            return settings().Rendering.QualityLevel end, STREAM_UNREADABLE)),
        note = "T2-25: this gates streaming distance, so it bounds how much of "
            .. "the world is in this file. RECORDED, NEVER CHANGED (D-7).",
    }
end

-- [2.4.1/STREAMHONEST]  AN UNREADABLE PROPERTY MUST SAY SO, NOT VANISH.
--
-- The block above was true of the CODE and false of the OUTPUT on exactly the
-- games it was written for. MEASURED, off the real Jailbreak client capture
-- (RO3D Bundle/evidence/probe-output/RO3D_streaming_606849621.json, one jobId,
-- 9 passes): `StreamingEnabled` reads `true` in 9 of 9, and
-- `StreamingTargetRadius`, `StreamingMinRadius`, `StreamingIntegrityMode` and
-- `StreamOutBehavior` read **`err` in 9 of 9** — they are not exposed to a
-- client VM at all (RO3D TEST_RESULTS.md, three independent passes, same
-- verdict). The old fallbacks were `nil` and `""`, so on a streaming game two
-- of those keys DISAPPEARED from the JSON entirely and two arrived empty, and
-- a reader of `.meta.json` could not tell "this client cannot read it" from
-- "the recorder did not record it" from "streaming is off". A missing field is
-- not a report. Every key is now always present and says which of the three it
-- is.
--
-- The same block also stamps the CLIENT GRAPHICS QUALITY, and that is not a
-- decoration: T2-25 measured that quality gates streaming distance, so it is an
-- upstream cause of how much of the world this file contains. MEASURED in the
-- SAME Jailbreak session: quality changed mid-session, `GraphicsQualityLevel`
-- 3 -> 21 (`SavedQualitySetting.QualityLevel1` -> `QualityLevel10`) between
-- clock 720 s and 2628 s, while the client's BasePart census over the session
-- ranged 14,450 to 38,905. Before this change the string "quality" appeared
-- ZERO times in this file, so nothing on disk recorded the setting that moved.
-- Per D-7 the recorder WARNS and never changes it.
-- (`STREAM_UNREADABLE` is declared above `_clientGraphics`, its first use.)
local function _streamingReport(scanStats)
    local function g(fn, fallback)
        local ok, v = pcall(fn)
        if ok and v ~= nil then return v end
        return fallback
    end
    local players = g(function() return Players:GetPlayers() end, {})
    local charsVisible, rootsVisible = 0, 0
    for _, p in ipairs(players) do
        local c = p.Character
        if c then
            charsVisible += 1
            if c:FindFirstChild("HumanoidRootPart") then rootsVisible += 1 end
        end
    end
    local rep = {
        enabled        = g(function() return workspace.StreamingEnabled end,
                           STREAM_UNREADABLE),
        targetRadius   = g(function() return workspace.StreamingTargetRadius end,
                           STREAM_UNREADABLE),
        minRadius      = g(function() return workspace.StreamingMinRadius end,
                           STREAM_UNREADABLE),
        integrityMode  = tostring(g(function()
            return workspace.StreamingIntegrityMode end, STREAM_UNREADABLE)),
        pauseMode      = tostring(g(function()
            return workspace.StreamOutBehavior end, STREAM_UNREADABLE)),
        playersInServer   = #players,
        charactersVisible = charsVisible,
        rootPartsVisible  = rootsVisible,
        -- [2.4.1/STREAMHONEST] the client setting that gates streaming distance
        -- (T2-25).  Reported, never changed — D-7.
        graphics = _clientGraphics(),
    }
    if scanStats then
        rep.humanoidsInWorld    = scanStats.humanoids
        rep.humanoidsNonPlayer  = scanStats.humanoidsNonPlayer
        rep.rigsResolved        = scanStats.rigsResolved
        rep.rigsUnresolved      = scanStats.rigsUnresolved
        rep.rigsEmpty           = scanStats.rigsEmpty
        rep.rigsOversize        = scanStats.rigsOversize
        rep.rigsReconcile       = scanStats.rigsReconcile
        rep.oversizeMaxParts    = scanStats.oversizeMaxParts
        rep.oversizeWorst       = scanStats.oversizeWorst
        -- [2.4.0/SCANRADIUS] the radius gate's own numbers travel with the
        -- streaming numbers, because a reader asking "why so few subjects?"
        -- has exactly two candidate answers and needs both to tell them apart:
        -- the server did not replicate it, or the radius refused it.
        rep.radiusStuds          = scanStats.radiusStuds
        rep.scanRadiusStuds      = scanStats.scanRadiusStuds
        rep.originMode           = scanStats.originMode
        rep.originReadable       = scanStats.originReadable
        rep.anchorsFound         = scanStats.anchorsFound
        rep.candidatesInRadius   = scanStats.candidates
        rep.refusedOutOfRadius   = scanStats.outOfRadius
        rep.rigsOutOfRadius      = scanStats.rigsOutOfRadius
        rep.anchorPosUnknown     = scanStats.anchorPosUnknown
        rep.nearestRejectedStuds = scanStats.nearestRejectedStuds
        rep.farthestKeptStuds    = scanStats.farthestKeptStuds
    end
    rep.meaning = "playersInServer vs charactersVisible, and humanoidsNonPlayer "
        .. "vs rigsResolved, are the two honest measures of what this CLIENT "
        .. "could see. A gap is not a recorder defect — it is the server not "
        .. "replicating, and it bounds every count taken from this file."
    return rep
end

----------------------------------------------------------------
-- Per-player include / exclude filter.
--
-- PLAYER_FILTER[uid] = "include" | "exclude" | nil(default).
--
-- Rule (as the user specified): if ANY player is explicitly "include",
-- then ONLY included players are recorded (everyone else is implicitly
-- excluded). Otherwise, everyone is recorded EXCEPT those explicitly
-- "exclude". A plain module-local (NOT _G) so it resets on each loader
-- re-execute — the user chose fresh-start-per-session.
--
-- Checked live in Tracker:snapshot every tick, so toggling takes effect
-- immediately even while a recording or Instant Replay is running.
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
-- Tracker — persistent per-player rig + last-pose cache. Lives across
-- sessions and across the instant-replay buffer.
----------------------------------------------------------------
local Tracker = {}; Tracker.__index = Tracker

-- [2.3.0/RADIUS] + [2.5.2/DEBUGVIEW]  THE TWO THRESHOLDS, ONE DEFINITION.
--
-- A subject ENTERS scope at R and only LEAVES at R * H. Through 2.5.1 those
-- two clamps were written out TWICE: once inside `Tracker:_radiusVerdict`,
-- which DECIDES, and once inside the Record tab's "From start" readout, which
-- REPORTS -- and a third copy was about to be written for the in-world
-- overlay. Two copies of a threshold is precisely how a readout comes to
-- disagree with the rule it reports on, which is this project's single most
-- repeated defect and the reason `_captureOrigin` was extracted in 2.4.0.
-- Both existing sites call this now, so a change to the clamps lands on the
-- decision and on every readout at once.
--
-- Static functions on `Tracker` rather than two file-scope locals, and NOT
-- for tidiness: MEASURED with the real Luau compiler, this file was at 199 of
-- the 200 locals Luau allows per function and the whole file is one function.
-- Six new file-scope names made it stop compiling. The Tracker is also the
-- honest home -- `Tracker:_radiusVerdict` is the rule these express.
--
-- `radiusBand` returns which of the three bands a distance falls in:
--   "in"    d <= R        inside the enter radius
--   "band"  R < d <= L    THE DEAD BAND hysteresis exists to create. A
--                         subject already in scope keeps recording here; one
--                         that is out stays out until it gets back under R.
--                         This band is the thing a user cannot perceive, and
--                         it is what two failing section-8 criteria are about.
--   "out"   d > L         past the leave radius
function Tracker.radiusBounds(cfg)
    local R = math.max(1, cfg.CAPTURE_RADIUS or 300)
    local H = math.max(1.0, cfg.RADIUS_HYSTERESIS or 1.2)
    return R, R * H
end

function Tracker.radiusBand(d, cfg)
    local R, L = Tracker.radiusBounds(cfg)
    if d <= R then return "in", R, L end
    if d <= L then return "band", R, L end
    return "out", R, L
end

-- [2.5.3/DVALERT]  ONE CLASSIFIER FOR A DEBUG ROW'S STATE.
--
-- Through 2.5.2 this decision tree existed in exactly one place -- inside
-- `rec.debugView:_colour`, where it chose a Color3 -- so nothing else could
-- reason about a row's state without writing a SECOND copy of it. That is
-- the defect this file has paid for repeatedly (two open-coded radius clamps
-- became `Tracker.radiusBounds` for the same reason one version earlier), and
-- `debugRows` needed the state in order to stop the cap hiding the alarm.
-- So the tree moved here, `_colour` became a lookup, and there is one
-- definition instead of two.
--
-- The names ARE the keys of `rec.debugView.COL`; a state with no colour is a
-- state that cannot be drawn, and the lookup falls back rather than erroring.
--
-- ROW_ALERT names the two states that mean SOMETHING IS WRONG, as opposed to
-- merely far away:
--   over     past the LEAVE radius and STILL RECORDING. Criterion 2's
--            failure, live. The first real Brookhaven recording measured uid
--            -1014 at 360.726 studs against a 360 leave radius.
--   pending  inside the ENTER radius and NOT RECORDING. Should last one
--            frame; if it is readable, admission is not happening per frame.
-- Both are, by construction, at the FAR end of a nearest-first sort, which is
-- why the cap could hide every one of them. See `Tracker:debugRows`.
Tracker.ROW_ALERT = { over = true, pending = true }

function Tracker.rowState(r)
    if r.exempt then return "exempt" end
    if r.band == nil then return "unknown" end
    if r.inScope then
        if r.band == "in"   then return "inside" end
        if r.band == "band" then return "band"   end
        return "over"
    end
    if r.band == "in"   then return "pending" end
    if r.band == "band" then return "waiting" end
    return "outNot"
end

function Tracker.new()
    return setmetatable({
        tracked  = {},
        pending  = {},
        currentT = 0,
        -- [2.5.0/JOINTS] THE JOINT ALARM'S COUNTERS. Initialised here rather
        -- than lazily with `(self.jointCols or 0) + 1`, because a nil that
        -- reads as zero is indistinguishable from a zero that was measured,
        -- and `#H` publishes these as a health finding. They are RECORDING
        -- scoped, not Tracker scoped -- see Tracker:resetRecordingCounters.
        jointCols  = 0,
        jointMoved = 0,
        -- [2.5.3/CAMTICK] Initialised, for the reason two lines up: a nil that
        -- reads as zero is indistinguishable from a zero that was measured.
        -- `camLastClock` stays nil on purpose -- "never emitted" is a fact and
        -- os.clock() has no value that means it.
        camTicks   = 0,
        -- ------------------------------------------------------------------
        -- [2.2.0/REVID]  REVISION LEDGER (the D-A / D-B / D2 fix)
        --
        -- The revision counter used to live ONLY on the entry object, so any
        -- path that did `self.tracked[uid] = nil` destroyed it and the next
        -- ensure* rebuilt the entity at rev 0 — a DIFFERENT slot table under
        -- an ALREADY-USED (uid, rev) key. MEASURED on the first ever live /4
        -- recording (2026-08-16_02-42-41__matchmaking__session):
        --   t=0.111  viewmodel detected at Players…ViewModelRoot   (8 parts)
        --   t=2.062  STATIC verdict -> self.tracked[VIEWMODEL_UID] = nil
        --   t=2.128  viewmodel detected at Workspace.ViewModels.FirstPerson
        --            (27 parts), debug log says "life 1 started" AGAIN
        -- and in the .rec: `#E u=-1 r=0` twice, no `#C` between them, and a
        -- second `#P u=-1 r=0 f=0` carrying 27 parts that SUPERSEDED slots
        -- 0..7 of the first. Slots 5/6/7 changed meaning inside one revision
        -- (LeftArmWrapped->Camera, RightArmWrapped->MeshPart, Camera->
        -- MeshPart_2) = D-B, and the slot table grew 8 -> 27 while the frame
        -- marked all 27 "unchanged" = D-A. 1567 of 1628 frames were
        -- undecodable. ONE root cause, two symptoms.
        --
        -- revLedger  uid -> the NEXT revision id this uid may open. Survives
        --            entry destruction, so a rebuilt entity never reuses a
        --            revision id and a slot table is immutable within (u,r).
        -- pendingClose  {u,r,t} records queued for `#C`. Queued HERE and not
        --            on the entry, because the entry is exactly the thing
        --            that gets destroyed — a close queued on it never drains.
        -- ------------------------------------------------------------------
        revLedger    = {},
        pendingClose = {},
        -- uid -> { uid, name, displayName, lives = { life, … } } for entities
        -- whose entry has been destroyed. rigData merges these so the sidecar
        -- describes EVERY revision the stream declared, not only the live ones.
        retired      = {},
        -- one-shot gate for the viewmodel scan diagnostic; fires once per
        -- Tracker (i.e. once per loader execute) when detection fails.
        _vmDiagGate = { done = false },
        -- ------------------------------------------------------------------
        -- 2.3.0 DISCOVERY / RADIUS state.
        --
        -- subjectUid  seed Instance -> uid. THE reason a subject that leaves
        --             the capture radius and comes back lands in the SAME
        --             slot: nothing about scope touches this map, so the uid,
        --             the revision and the slot table all survive dormancy.
        --             Only the seed being destroyed retires the entry.
        -- annot       queued ANNOTATION records (#R presence transitions, #O
        --             seat occupancy). On the tracker, not on the entry, for
        --             the same reason pendingClose is: the entry is the thing
        --             that gets destroyed.
        -- ------------------------------------------------------------------
        subjectUid     = {},
        subjectNextUid = SUBJECT_UID_BASE,
        annot          = {},
        seedPos        = {},   -- seed -> position at the previous scan
        scanStats      = nil,
        scanBusy       = false,
        scanAt         = 0,
        scanMs         = 0,
        scanCount      = 0,
        subjectsSeen   = 0,
        subjectsCapped = 0,
        -- [2.4.0/NEARFIRST] candidates inside the SCAN radius but outside the
        -- ENTER radius and not yet tracked. They are not declared, and the
        -- count is what stops that from being silent.
        subjectsDeferred = 0,
        rankStats      = nil,
        originMode     = nil,
        originUnreadableTicks = 0,
    }, Tracker)
end

-- `reset` drops every entry. It must go through the ledger like every other
-- teardown or the next capture reuses live revision ids.
function Tracker:reset()
    for _, e in pairs(self.tracked) do
        self.revLedger[e.uid] = (e.rev or 0) + 1
    end
    self.tracked = {}
    self.retired = {}
    table.clear(self.pendingClose)
end

-- [2.5.0/JOINTS]  PER-RECORDING COUNTERS, RESET AT THE RECORDING BOUNDARY.
--
-- `jointCols` / `jointMoved` are the ONLY thing in the format that can say
-- "the Animator wrote nothing and we recorded N columns of identity per rig
-- per frame" -- the failure this feature is most likely to have on a real
-- client, and the one nothing else in the file would reveal. They are
-- published per file in `#H`.
--
-- But the Tracker deliberately OUTLIVES a recording (`local rec = { tracker =
-- Tracker.new() }` at module scope, so Instant Replay can save a clip of
-- subjects discovered before Start), and `Tracker:reset` -- which does exist
-- -- is called NOWHERE. So without this the second recording of a session
-- reports the first one's joint totals, and an alarm that counts a previous
-- recording is not an alarm.
--
-- Separate from `Tracker:reset` ON PURPOSE: that one drops `tracked` and rolls
-- every revision, which is exactly what a recording boundary must NOT do (the
-- IR ring buffer and `redeclareAll` both depend on the entries surviving).
-- This resets counters and nothing else.
function Tracker:resetRecordingCounters()
    self.jointCols  = 0
    self.jointMoved = 0
    -- [2.5.3/CAMTICK] Recording-scoped like the two above: `camTicks` answers
    -- "did the camera reach THIS file", so it must not carry a previous
    -- recording's count into a new one. `camLastClock` is deliberately NOT
    -- cleared -- it is a freshness stamp, not a count, and the freshness
    -- window (3 tick intervals) retires it on its own within ~0.1 s.
    self.camTicks   = 0
end

-- [2.2.0/REVID] The revision id a FRESH entry for `uid` must open on. 0 the
-- first time, and strictly monotonic thereafter no matter how the previous
-- entry died.
function Tracker:_openRev(uid)
    local r = self.revLedger[uid] or 0
    self.revLedger[uid] = r + 1
    return r
end

-- [2.2.0/REVID] THE ONLY sanctioned way for an entry to leave `self.tracked`.
-- Queues the `#C` for the revision it was on and advances the ledger, so the
-- stream always says "this revision ended" and the id is never handed out
-- twice. `reason` is for the debug log only.
function Tracker:_retireEntry(uid, closeT, reason, debugLog)
    local e = self.tracked[uid]
    if not e then return false end
    local r = e.rev or 0
    -- The stream DECLARED this revision (#E/#P/#J), so the .rig.json must
    -- describe it or the importer holds frame columns it cannot build parts
    -- for. The dying entry's lifeHistory used to be destroyed with the entry,
    -- which is why the first live recording's sidecar has no trace of the
    -- 8-slot storage-template viewmodel that occupies its first 61 frames.
    -- Carried on the TRACKER, for the same reason the close queue is.
    local keep = self.retired[uid]
    if not keep then keep = { lives = {} }; self.retired[uid] = keep end
    keep.uid          = uid
    keep.name         = e.rig and e.rig.name
    keep.displayName  = e.displayName
    keep.kind         = e.subjectKind
                        or (e.isViewmodel and "viewmodel" or "player")
    keep.lastSeenClock = e.lastSeenClock or keep.lastSeenClock
    for _, life in ipairs(e.lifeHistory or {}) do
        keep.lives[#keep.lives + 1] = life
    end
    keep.lives[#keep.lives + 1] = {
        rev             = r,
        fromT           = math.max(0, e.lifeFromT or 0),
        toT             = math.max(0, closeT or self.currentT or 0),
        rigType         = e.rig and e.rig.rigType,
        parts           = e.rig and e.rig.parts,
        partSpans       = self:_spansSnapshot(e, closeT or self.currentT or 0),
        joints          = e.rig and e.rig.joints,
        clothing        = e.rig and e.rig.clothing,
        characterMeshes = e.rig and e.rig.characterMeshes,
        externalParts   = e.rig and e.rig.externalParts,
        bindPose        = e.rig and e.rig.bindPose,
        isViewmodel     = e.isViewmodel,
        sourcePath      = e.rig and e.rig.sourcePath,
        retiredBecause  = reason,
    }
    -- Only close a revision the stream actually OPENED. `e.declared` is set by
    -- drainDeclarations when the `#E` is written; if the entry dies before its
    -- first drain there is nothing in the file to close, and emitting `#C` for
    -- a (u,r) that has no `#E` would be a dangling record a reader has to
    -- guess about. The ledger still advances either way — the id is burned.
    if e.declared then
        self.pendingClose[#self.pendingClose + 1] =
            { u = uid, r = r, t = math.max(0, closeT or self.currentT or 0) }
    end
    self.revLedger[uid] = r + 1
    self.tracked[uid] = nil
    if debugLog then
        debugLog(fmt("uid=%d revision %d RETIRED at t=%.2fs (%s) — #C queued, "
            .. "next revision for this uid is %d",
            uid, r, closeT or self.currentT or 0, reason or "?", r + 1))
    end
    return true
end

-- Queue one ANNOTATION record. Annotations are diagnostic: a reader that drops
-- every one of them still decodes every frame correctly. See the record table
-- at the top of this file for why that distinction is load-bearing.
function Tracker:_annot(tag, obj)
    self.annot[#self.annot + 1] = { tag = tag, obj = obj }
end

-- The part a subject's distance is measured from. Re-points to the first live
-- ref when the previous anchor is destroyed or streamed out — WITHOUT that,
-- one dead anchor part froze the whole subject's scope verdict forever, and
-- the subject would sit at its last pose for the rest of the recording. Nil
-- means the subject has no live part at all, which is a different fact and is
-- handled by the caller.
-- [2.5.2/DEBUGVIEW] `noWrite` returns the SAME anchor by the SAME selection
-- order without re-pointing `entry.scopeAnchor`. It exists so the in-world
-- debug view can find something to hang a label on without mutating state the
-- radius rule reads: a readout that changes what it is reading is not a
-- readout. A second copy of the selection order would have been the other
-- half of the same mistake, so it is one function with a flag instead. Every
-- pre-2.5.2 call site passes no second argument and is unchanged in behaviour.
function Tracker:_liveAnchor(entry, noWrite)
    local a = entry.scopeAnchor
    if a and a.Parent then return a end
    for _, r in ipairs(entry.refs or {}) do
        if r.inst and r.inst.Parent then
            if not noWrite then entry.scopeAnchor = r.inst end
            return r.inst
        end
    end
    if entry.seed and entry.seed.Parent and entry.seed:IsA("BasePart") then
        if not noWrite then entry.scopeAnchor = entry.seed end
        return entry.seed
    end
    return nil
end

-- [2.3.0/RADIUS]  THE RADIUS RULE, WITH HYSTERESIS.
--
-- Record what is within CAPTURE_RADIUS of the capture origin; stop recording a
-- subject when it leaves. Three things this has to get right, and every one of
-- them is a real failure mode rather than a nicety:
--
--  1. HYSTERESIS. Enter at R, leave at R * RADIUS_HYSTERESIS (1.2 -> 360 studs
--     at the 300 default). Without the gap a subject standing on the boundary
--     flips its presence bitmap on every tick, which costs a full row every
--     time and litters the sidecar with one-tick spans.
--  2. SAME SLOT ON RETURN. Scope is NOT a lifecycle event. Leaving does not
--     retire the entry, does not roll the revision and does not touch the slot
--     table — `Tracker.subjectUid` is keyed on the seed Instance and survives.
--     If leaving retired the entry, one NPC that walked out and back would
--     import as two (then three) armatures.
--  3. NO INTERPOLATION ACROSS THE GAP. Handled by the mechanism that already
--     exists rather than a parallel one: on exit every slot is marked lost, so
--     `_updateSpan` CLOSES its presence span and `_entityRecord`'s rule 2
--     (`entry.partLost[i] ~= false`) forces a full pose for every slot on
--     return. A CONSUMER therefore sees a gap, not a 30-second tween across
--     the map. The `#R` record states the gap in the stream as well, so a
--     reader never has to INFER it by diffing which uids appear per frame —
--     inference is what this project keeps getting wrong.
--
--     CORRECTED IN 2.3.2. Through 2.3.1 this read "THE IMPORTER therefore sees
--     a closed span and a keyed-off visibility window" — a claim about a
--     different component, asserted from inside this one, which is this
--     project's named failure mode. It was wrong twice over:
--       * the Blender importer READS ROCORDER/3 ONLY and refuses a /4 file
--         outright (blender_addon: READS_REC_FORMAT = "ROCORDER/3"), so it
--         never sees this stream. The bridge is recorder_v2/v4_to_v3.py.
--       * through that bridge the WHOLE-ENTITY gap did survive — :snapshot
--         omits an out-of-scope subject's chunk entirely, so it never reaches
--         the converter's entity list, and that half of the claim held. But
--         PARTIAL presence did not: the converter ignored the presence bitmap
--         and wrote a pose for every declared slot, inventing the identity
--         pose — position (0,0,0), the WORLD ORIGIN — for any slot that had
--         never been posed. MEASURED on the two real recordings: 27 and
--         76,560 such poses.
--     The converter is fixed and is now gated by
--     recorder_v2/verify_presence_bridge.py (19 arms, every one measured from
--     file bytes rather than from the converter's own report). NOTHING IN THIS
--     FILE CHANGED as a result — the recorder was already correct. What
--     changed is that the sentence above no longer asserts something about a
--     neighbour nobody had checked. Reasoning in CAPTURE_LAYER.md 3; working
--     notes in evidence/replay/blender/results/GAP_FINDINGS.md.
--
-- Returns `true` when the entity should emit columns this tick.
function Tracker:_radiusVerdict(entry, origin, cfg, debugLog)
    -- PLAYERS AND THE VIEWMODEL ARE NEVER RADIUS-CULLED. The user's rule, and
    -- it is also the only one that survives contact with a shot: the subject
    -- of a replay is the people in it.
    if not entry.isSubject then return true end
    if origin == nil then
        -- Capture origin unreadable (no camera, no local character). HOLD the
        -- current verdict rather than inventing one, and count it — a silent
        -- fallback here would quietly change what the file contains.
        self.originUnreadableTicks += 1
        return entry.inScope ~= false
    end
    local anchor = self:_liveAnchor(entry)
    if anchor == nil then return entry.inScope ~= false end
    local okp, pos = pcall(function() return anchor.Position end)
    if not okp or pos == nil then return entry.inScope ~= false end

    -- [2.5.2/DEBUGVIEW] These two clamps used to be open-coded here and
    -- copied in the Record-tab readout. `Tracker.radiusBounds` is now the
    -- only place they exist. Identical arithmetic: L is exactly the old R * H.
    local R, L = Tracker.radiusBounds(cfg)
    local d = (pos - origin).Magnitude
    local was = entry.inScope ~= false
    local now = was and (d <= L) or (d <= R)
    if now ~= was then
        self:_setScope(entry, now, d, "radius", debugLog)
    end
    entry.lastDist = d
    return now
end

-- Apply a scope transition. `enter` true = came into capture scope.
function Tracker:_setScope(entry, enter, dist, why, debugLog)
    entry.inScope = enter
    local t = math.max(0, self.currentT or 0)
    if not enter then
        -- Close every presence span and force the next emitted frame to spell
        -- every slot out in full. `partLost` is the SAME state `_entityRecord`
        -- reads for rule 2, so there is exactly one mechanism here, not two.
        for i = 1, #(entry.refs or {}) do
            if entry.partLost[i] ~= true then
                self:_updateSpan(entry, i, true)
                entry.partLost[i] = true
            end
        end
        -- [2.5.0/JGAP]  THE JOINT HALF OF THE SAME RULE, AND IT IS NOT FREE.
        --
        -- The [2.5.0/JOINTS] block in `_entityRecord` used to CLAIM this
        -- happened by itself: "when a subject leaves scope every part goes
        -- absent, so every joint goes absent, jLost flips, and the frame on
        -- return is forced full". That reasoning is wrong, and MEASURED wrong
        -- (verify_joint_survival.py arm A, 2026-08-18): an out-of-scope entity
        -- emits NO FRAME AT ALL, so `_entityRecord` never runs, never
        -- evaluates `live`, and never observes the absence it was supposed to
        -- infer. `jLost` stayed false across a 30-frame cull gap and the
        -- return frame spelled out all 3 PARTS while marking both JOINTS
        -- `unchanged` -- an elision against a pose from before a gap the file
        -- itself declares with an `#R`. A reader that honours the bit gets a
        -- stale transform; the part stream took ten rounds to stop doing
        -- exactly this.
        --
        -- So the joint half is set HERE, beside `partLost`, in the one place
        -- that actually knows a gap happened. One mechanism for the gap, not
        -- two -- the same argument `partLost` makes two lines up. Joints have
        -- no presence SPAN (`#S` lives on the slot index space only), so there
        -- is nothing to close; `jLost` is the whole of it.
        if self.captureJoints then
            local jl = entry.rig and entry.rig.joints
            if jl then
                entry.jLost = entry.jLost or {}
                for i = 1, #jl do entry.jLost[i] = true end
            end
        end
        entry.scopeExits = (entry.scopeExits or 0) + 1
    else
        entry.scopeEnters = (entry.scopeEnters or 0) + 1
    end
    self:_annot("R", {
        u = entry.uid, r = entry.rev or 0, t = t,
        i = enter and true or false,
        d = dist and (math.floor(dist * 100 + 0.5) / 100) or nil,
        w = why,
    })
    if debugLog then
        debugLog(fmt("uid=%d %s capture scope at t=%.2fs (%s%s)", entry.uid,
            enter and "ENTERED" or "LEFT", t, why,
            dist and fmt(", d=%.1f studs", dist) or ""))
    end
end

-- [2.5.2/DEBUGVIEW]  THE TRACKER PUBLISHES ITS OWN READOUT.
--
-- The in-world overlay draws these rows and does no arithmetic of its own.
-- That is the whole reason this function lives HERE instead of the UI walking
-- `self.tracked` itself. The recurring defect in this project is code that is
-- right wrapped in bookkeeping that reports on it INDEPENDENTLY and then
-- disagrees: three rocorder headers claimed code that did not exist, a .blend
-- filename claimed it avoided the defect it shipped, a gate read a 400-char
-- prefix of a 5,238-char header and declared a valid recording UNKNOWN. A
-- view that re-derived distance or re-evaluated the radius rule would be that
-- defect in a new place, and worse here than anywhere, because the entire
-- reason the user asked for this view is to SEE the radius rule.
--
-- FIELD BY FIELD, where each number comes from:
--   uid / rev / name / kind   the entry, as it was declared into the file.
--   dist   SUBJECTS: `entry.lastDist` -- the number `_radiusVerdict` used on
--          the last frame it ran, never re-measured. If the overlay and the
--          file ever disagree about a subject's distance, that is a stale
--          field, which is visible, rather than a second opinion, which is
--          not.
--          PLAYERS AND THE VIEWMODEL: no radius rule governs them at all
--          (`_radiusVerdict` returns true before it measures anything), so
--          there is no rule value to read. The row measures one, from the
--          same `_captureOrigin()`, and flags the row `exempt` so the UI can
--          never show them a band verdict that does not apply.
--   band   `Tracker.radiusBand`, which `_radiusVerdict` itself is built on.
--   inScope   `entry.inScope` verbatim: the recorder's own answer to "is this
--          entity emitting columns right now".
--   slots  `#entry.refs`, and the count of slots for which
--          `entry.partLost[i] ~= true` -- `_entityRecord`'s own predicate for
--          a slot that is not lost, not a second definition of presence.
--
-- IT WRITES NOTHING. Not a field on an entry, not a counter, not an annot.
-- `_liveAnchor` is called with noWrite so it cannot even re-point
-- `scopeAnchor`. Switching a debug view on must not change the recording.
-- [2.5.3/ONEROSTER]  THE ROWS ARE NOT BUILT HERE ANY MORE.
--
-- Through 2.5.2 this function built them, with its own copy of the source
-- classifier, its own copy of "a subject's distance is `lastDist` and nobody
-- else's is", its own present-count and its own read-only anchor -- all four
-- also written, independently, into `Tracker:rosterSnapshot` the same evening.
-- Two builders that agreed on the day they were written and had no mechanism
-- to keep agreeing. There is one builder now, and this function is what the
-- overlay needs ON TOP of it: a different ORDER, a cap, and a census.
function Tracker:debugRows(cfg, limit)
    local rows = self:rosterSnapshot(cfg).rows
    -- Every row's state comes from ONE classifier, `Tracker.rowState`, which
    -- is the same function the overlay's `_colour` calls to pick a colour.
    for i = 1, #rows do rows[i].state = Tracker.rowState(rows[i]) end

    -- NEAREST FIRST, unknown distance last. Truncation happens AFTER the sort
    -- and the caller is handed the untruncated total, because a view that
    -- silently drew an arbitrary subset would be lying at exactly the moment
    -- the user most needs it not to be.
    --
    -- [2.5.3/DVALERT]  CORRECTED, AND THE CORRECTION WAS MEASURED FIRST.
    -- Through 2.5.2 this comment read "the same order `Subjects.rank` cuts
    -- the subject cap on, so the labels that survive this cap are the ones
    -- that cap would have kept". That justification is FALSE in the only
    -- direction that matters: `Subjects.rank` pass 1 admits every candidate
    -- that ALREADY HAS AN ENTRY regardless of distance and regardless of
    -- MAX_SUBJECTS -- there is deliberately no `n < maxSubjects` test in
    -- pass 1 -- so it NEVER evicts a tracked subject for being far. And
    -- `self.tracked` is precisely that already-admitted population. Cutting
    -- it nearest-first mirrored nothing.
    --
    -- What it did instead: the ALERT states (`Tracker.ROW_ALERT`) are by
    -- construction the FARTHEST rows there are, so the tail the cap cut was
    -- the alarm. verify_debugview_behaviour.py arm A3 MEASURED it on the
    -- 2.5.2 code, reading the labels back off the BillboardGuis: 30 tracked,
    -- 6 past the leave radius and STILL RECORDING, cap 24 -> ZERO of the six
    -- drawn, under a banner that said "drawn 24 / tracked 30 (CAPPED at 24)"
    -- and named no state. A debug view that hides the defect it was built to
    -- expose is this project's named failure mode wearing a new hat.
    local function byDist(a, b)
        local da = a.dist or math.huge
        local db = b.dist or math.huge
        if da == db then return a.uid > b.uid end
        return da < db
    end
    table.sort(rows, byDist)
    local total = #rows

    -- The census is taken over the WHOLE set BEFORE truncation, so the banner
    -- can state WHAT the cap is hiding and not merely HOW MUCH.
    local census = { total = total, drawnCap = limit, hidden = 0,
                     hiddenAlert = 0, promoted = 0, by = {}, hiddenBy = {} }
    for i = 1, total do
        local s = rows[i].state
        census.by[s] = (census.by[s] or 0) + 1
    end

    if limit and limit > 0 and total > limit then
        -- PROMOTION, NOT RE-ORDERING. The nearest-first order above is left
        -- exactly as it was for the ordinary case; only when the cap actually
        -- bites does an alert row from outside the window trade places with
        -- the farthest NON-alert row inside it. Nearest alert wins, alerts
        -- already inside cost nothing, and if the window fills with alerts
        -- the loop stops and the remainder is counted as hidden rather than
        -- quietly dropped. The window is re-sorted afterwards so what is
        -- drawn is still monotonic in distance.
        local j = limit
        for i = limit + 1, total do
            if Tracker.ROW_ALERT[rows[i].state] then
                while j >= 1 and Tracker.ROW_ALERT[rows[j].state] do j = j - 1 end
                if j < 1 then break end
                rows[i], rows[j] = rows[j], rows[i]
                census.promoted = census.promoted + 1
                j = j - 1
            end
        end
        for i = limit + 1, total do
            local s = rows[i].state
            census.hidden = census.hidden + 1
            census.hiddenBy[s] = (census.hiddenBy[s] or 0) + 1
            if Tracker.ROW_ALERT[s] then
                census.hiddenAlert = census.hiddenAlert + 1
            end
        end
        for i = total, limit + 1, -1 do rows[i] = nil end
        table.sort(rows, byDist)
    end
    return rows, total, census
end

-- Seat occupancy, for vehicles. Cheap (one property read per seat) and run on
-- the same tick as the pose sample so the transition time is the frame time.
--
-- WHAT HAPPENS WHEN A PLAYER SITS IN A VEHICLE — decided, and this is the
-- reasoning, because it is the question the shape of the format turns on:
-- the player STAYS ITS OWN ENTITY, recorded in world space, and is NOT
-- absorbed into the vehicle's slot table. `#O` states the relationship and
-- the importer may parent later if it wants to.
--   * Absorbing would CHANGE a vehicle's slot table mid-revision, because
--     SeatWeld joins the character into the assembly. That is D-B — the exact
--     defect 2.2.0 exists to fix — reintroduced deliberately.
--   * D-3 settled that v1 is world space, so parenting buys nothing now and
--     is a reversible per-entity EDIT op later.
--   * The rejected alternative was "record the vehicle relative to the driver
--     while occupied". It halves the bytes and makes the whole clip
--     undecodable if the driver's rows are ever culled by the radius rule.
function Tracker:_seatWatch(entry, debugLog)
    local seats = entry.seats
    if not seats then return end
    for _, s in ipairs(seats) do
        local inst = s.inst
        local occ = nil
        if inst and inst.Parent then
            local ok, h = pcall(function() return inst.Occupant end)
            if ok then occ = h end
        end
        if occ ~= s.last then
            s.last = occ
            local pid = nil
            if occ and occ.Parent then
                local ok, pl = pcall(function()
                    return Players:GetPlayerFromCharacter(occ.Parent)
                end)
                if ok and pl then pid = pl.UserId end
            end
            self:_annot("O", {
                u = entry.uid, r = entry.rev or 0,
                t = math.max(0, self.currentT or 0),
                p = pid, s = s.slot, i = occ ~= nil,
            })
            if debugLog then
                debugLog(fmt("uid=%d seat slot[%d] %s (occupant uid=%s)",
                    entry.uid, s.slot, occ and "OCCUPIED" or "VACATED",
                    tostring(pid)))
            end
        end
    end
end

function Tracker:_makeEncoder(posPrec, rotPrec)
    local posFmt = "%." .. posPrec .. "f"
    local rotFmt = "%." .. rotPrec .. "f"
    local lineFmt = posFmt .. "," .. posFmt .. "," .. posFmt .. ","
                 .. rotFmt .. "," .. rotFmt .. "," .. rotFmt .. "," .. rotFmt
    return function(cf)
        local px,py,pz, r00,r01,r02, r10,r11,r12, r20,r21,r22 = cf:GetComponents()
        local qx,qy,qz,qw = matrixToQuat(r00,r01,r02,r10,r11,r12,r20,r21,r22)
        return fmt(lineFmt, px,py,pz, qx,qy,qz,qw)
    end
end

-- Re-scan for newly-attached parts (a tool/accessory equipped mid-recording)
-- and append them. Only APPENDS — never reorders/removes — so the positional
-- frame indices stay aligned (new parts simply have no keyframes before they
-- appeared, exactly like a late-joining player). Also enqueues assets for
-- the new part — the previous "append only, don't enqueue" behavior meant
-- a tool equipped mid-recording (Handle ATTACHED) showed up in the .rec
-- file but its mesh/texture had to be rescued by the end-of-recording legacy
-- HTTP pass, never appearing in the live extractor UI.
function Tracker:_appendNewParts(entry, char, encode, debugLog)
    local used = {}
    for _, r in ipairs(entry.refs) do used[r.name] = true end
    local function uniqueName(raw)
        local nm = sanitizeName(raw)
        local cand, i = nm, 1
        while used[cand] do i = i + 1; cand = nm .. "_" .. i end
        used[cand] = true
        return cand
    end
    local added = 0
    for _, desc in ipairs(char:GetDescendants()) do
        if desc:IsA("BasePart") and not entry.known[desc] then
            entry.known[desc] = true
            local nm = uniqueName(desc.Name)
            local idx = #entry.refs + 1
            local info = partInfo(desc, nm)
            entry.refs[idx] = { name = nm, inst = desc }
            entry.rig.parts[idx] = info
            entry.last[idx] = encode(desc.CFrame)
            -- ROCORDER/4: a new slot must be DECLARED in the stream before any
            -- frame references it, and it must be declared as belonging to the
            -- CURRENT revision. `entry.slotOf` is keyed on the live Instance,
            -- never on the name — that is the whole of fix 1: a part can only
            -- ever be APPENDED to a revision's slot table, so no part
            -- appearing or disappearing can shift a slot that already exists.
            entry.slotOf[desc] = idx
            entry.declSlots[idx] = true
            added += 1
            if debugLog then
                debugLog(fmt("uid=%d slot[%d] %s ATTACHED mid-recording (%s)",
                    entry.uid, idx - 1, nm, info.shape or "?"))
            end
            if EXTRACT_OK then
                enqueuePartAssets(desc, info, entry.uid, entry.displayName)
            end
        end
    end
    if added > 0 then
        -- The joint graph is keyed on slot index, so appending slots can make
        -- previously-unresolvable (-1) endpoints resolvable. Re-collect and
        -- re-declare; a later #J for the same (u,r) supersedes the earlier one.
        -- [2.5.0/JIDENT] THROUGH _mergeJoints, never by assignment: the fresh
        -- list's ORDER is whatever GetDescendants() produced this time, and an
        -- established joint index may not be renumbered.
        local fj, fi = collectJoints(char, entry.refs, debugLog, entry.uid)
        self:_mergeJoints(entry, fj, fi, debugLog)
        entry.declJoints = true
    end
    return added
end

-- ---------------------------------------------------------------------------
-- [2.4.3/JOINTRETRY]  A LIFE MUST NOT BE SEALED WITH A BODY AND NO SKELETON.
--
-- MEASURED on a delivered artifact, by decoding it — `rivGAP300.rig.json`,
-- 66 players, 422 revisions: SIX revisions declare all sixteen R15 body part
-- names and ZERO joints (uid 4990658084 rev 2, uid 1182978458 revs 7/8/10,
-- uid 7663727202 rev 21, uid 5155451383 rev 16 — 1-based). Every one of the
-- six is a RESPAWN life; not one is a first life. Every one reports
-- rigType="Custom" while carrying the full R15 name set, which is the same
-- symptom seen from the other side: `captureRig` reads
-- `humanoid.RigType` and the Motor6Ds at the same moment, and on those six it
-- read the character before either existed.
--
-- WHY ONLY RESPAWNS. `Tracker:ensure` has a readiness gate — it refuses to
-- capture until a HumanoidRootPart AND a Motor6D exist (2 s grace for
-- genuinely jointless models). `Tracker:_rebuildRefs`, the respawn path, calls
-- `captureRig` the instant `player.Character` changes identity, with no gate
-- at all. Roblox hands over the new Character before it is assembled, so the
-- rig is snapshotted parts-first and the joint graph is empty.
--
-- WHY NOTHING REPAIRED IT LATER. The only later `collectJoints` call is inside
-- `_appendNewParts`, and it is guarded by `added > 0`. A respawn captures all
-- thirty parts in one go, so the next second's rescan finds nothing new,
-- `added` is 0, and the empty joint graph is never revisited. It is then
-- sealed into `lifeHistory` by the NEXT respawn and written to the sidecar.
--
-- WHAT IT COSTS DOWNSTREAM: the importer parents bones through the joint list.
-- A revision with 15 body parts and no joints imports as fifteen PARENTLESS
-- bones — a life with no skeleton to pose, retarget, or resolve a parent
-- against — and the merge key that collapse compares includes the merged
-- parent, so those parts also cannot share an object with the identical parts
-- of the neighbouring life. The retracted "15 objects never return" claim in
-- REPLAY_STATUS §3.15 was this defect misread through Blender's object names.
--
-- THE RETRY. On the rescan throttle the tracker already runs (~1 Hz), a life
-- whose joint graph is EMPTY re-collects. Three things bound it so it cannot
-- become a per-second tree walk:
--   * it returns immediately once `#joints > 0` — the common case never pays;
--   * a cheap `FindFirstChildWhichIsA("Motor6D", true)` probe runs before the
--     full `collectJoints` walk, so a genuinely jointless model (an anchored
--     prop, a vehicle body) costs the probe and nothing more;
--   * `JOINT_RETRY_MAX` caps the attempts, because `collectJoints` can also
--     return 0 with Motor6Ds present (both endpoints outside the slot table),
--     and that case must stop rather than retry for the length of a session.
-- The budget is per LIFE: `_rebuildRefs` clears it, so every respawn gets a
-- fresh one.
--
-- PROVEN by `evidence/replay/recorder_v2/verify_rig_joints.py`, which extracts
-- `collectJoints` / `_appendNewParts` / `_retryJoints` from THIS FILE BY TEXT,
-- drives them over a character that gains its Motor6Ds late, WRITES a
-- `.rig.json`, and hands that file to a checker that also fails the real
-- delivered `rivGAP300.rig.json`.
local JOINT_RETRY_MAX = 15   -- ~15 s at the 1 Hz rescan throttle

-- ---------------------------------------------------------------------------
-- [2.5.0/JIDENT]  THE JOINT INDEX IS AN IDENTITY, AND IT IS APPEND-ONLY.
--
-- Once a frame line carries a joint column, index `i` in `#J`'s `j` array is
-- the ONLY thing that says which joint that column belongs to. `#J` is
-- re-emitted whole (`drainDeclarations` sinks `j = e.rig.joints`) every time
-- `_appendNewParts` or `_retryJoints` re-collects, and `collectJoints` builds
-- its list from `GetDescendants()`, whose order is not contracted. So without
-- this function a second `#J` inside one revision could reorder the array and
-- every joint column written before it would silently mean a different joint.
--
-- That is D-B — "slots 5/6/7 changed MEANING inside revision 0" — one index
-- space over. The part stream's answer was: a slot table GROWS, never
-- redefines. This is the same answer for joints:
--
--   * a joint already at index i STAYS at index i; its `c0`/`c1`/slot fields
--     are UPDATED in place, because a late `_appendNewParts` is exactly how a
--     -1 endpoint becomes a real slot and that refinement must land;
--   * a joint the previous collection did not have is APPENDED;
--   * a joint that has DISAPPEARED keeps its index and is reported ABSENT in
--     the joint presence bitmap. It is never removed, because removing it
--     would renumber everything after it.
--
-- IDENTITY KEY, in order of preference:
--   1. the live `Motor6D` Instance, when the previous collection's instance is
--      still the same object. Exact, and free.
--   2. `name .. "\0" .. part0 .. "\0" .. part1` using the REF NAMES, which
--      `uniqueName` already guarantees unique within a rig. This is what
--      survives a Motor6D being destroyed and rebuilt by the game — common on
--      weapon swaps, which is precisely when `_appendNewParts` fires.
-- A joint whose key collides with one already claimed this pass is appended
-- rather than merged, so a duplicate can never steal an established index.
local function _jointKey(j)
    return tostring(j.name) .. "\0" .. tostring(j.part0) .. "\0" .. tostring(j.part1)
end

function Tracker:_mergeJoints(entry, fresh, freshInsts, debugLog)
    fresh = fresh or {}
    freshInsts = freshInsts or {}
    local old      = entry.rig.joints or {}
    local oldInsts = entry.jointInsts or {}
    if #old == 0 then
        entry.rig.joints  = fresh
        entry.jointInsts  = freshInsts
        return #fresh, 0
    end
    local byInst, byKey = {}, {}
    for i, j in ipairs(old) do
        if oldInsts[i] then byInst[oldInsts[i]] = i end
        local k = _jointKey(j)
        if byKey[k] == nil then byKey[k] = i end
    end
    local claimed, updated, appended = {}, 0, 0
    for fi, j in ipairs(fresh) do
        local inst = freshInsts[fi]
        local at = (inst and byInst[inst]) or byKey[_jointKey(j)]
        if at and not claimed[at] then
            claimed[at] = true
            old[at] = j                       -- refine in place, keep the index
            oldInsts[at] = inst
            updated += 1
        else
            old[#old + 1] = j
            oldInsts[#old] = inst
            appended += 1
        end
    end
    entry.rig.joints = old
    entry.jointInsts = oldInsts
    if appended > 0 and debugLog then
        debugLog(fmt("uid=%s joint graph grew %d -> %d (%d refined in place, "
            .. "%d appended); no existing joint index was renumbered",
            tostring(entry.uid), #old - appended, #old, updated, appended))
    end
    return updated, appended
end

function Tracker:_retryJoints(entry, char, debugLog)
    if not char then return false end
    local rig = entry.rig
    if not rig then return false end
    if rig.joints and #rig.joints > 0 then return false end
    if (entry.jointRetries or 0) >= JOINT_RETRY_MAX then return false end
    entry.jointRetries = (entry.jointRetries or 0) + 1
    -- Probe before walking. A model that has no Motor6D anywhere has nothing
    -- for collectJoints to find, and paying for the full walk once a second
    -- for the rest of the session is exactly the cost this guard exists for.
    local okProbe, hasMotor = pcall(function()
        return char:FindFirstChildWhichIsA("Motor6D", true) ~= nil
    end)
    if not okProbe or not hasMotor then
        if entry.jointRetries == JOINT_RETRY_MAX and debugLog then
            debugLog(fmt("uid=%s JOINT RETRY gave up after %d attempts — no "
                .. "Motor6D ever appeared; this life is recorded with an "
                .. "EMPTY joint graph", tostring(entry.uid), JOINT_RETRY_MAX))
        end
        return false
    end
    local okCollect, joints, jinsts = pcall(collectJoints, char, entry.refs,
                                            debugLog, entry.uid)
    if not okCollect or not joints or #joints == 0 then
        if entry.jointRetries == JOINT_RETRY_MAX and debugLog then
            debugLog(fmt("uid=%s JOINT RETRY gave up after %d attempts — "
                .. "Motor6Ds exist but none resolves to a tracked slot pair; "
                .. "this life is recorded with an EMPTY joint graph",
                tostring(entry.uid), JOINT_RETRY_MAX))
        end
        return false
    end
    -- [2.5.0/JIDENT] `rig.joints` is empty on this path by the guard at the
    -- top, so the merge degenerates to an assignment — but it is still routed
    -- through it so there is exactly ONE place that writes `rig.joints` on a
    -- tracked entry, and adding a second one later cannot forget the rule.
    self:_mergeJoints(entry, joints, jinsts, debugLog)
    -- The joint graph is late, so the stream's `#J` for this (uid, rev) has to
    -- be re-issued; `drainDeclarations` supersedes the earlier one.
    entry.declJoints = true
    if debugLog then
        debugLog(fmt("uid=%s JOINT RETRY filled an EMPTY joint graph on "
            .. "attempt %d — %d Motor6Ds, %d parts. The life was captured "
            .. "before the rig was assembled (respawn path has no readiness "
            .. "gate); without this the revision would ship parentless bones.",
            tostring(entry.uid), entry.jointRetries, #joints,
            #(rig.parts or {})))
    end
    return true
end

-- Re-run partInfo on existing refs and enqueue any assets that materialized
-- since the initial ENSURE. Avatars stream in stages on Roblox: skeleton +
-- Motor6Ds first (which the readiness gate waits for), THEN mesh content
-- attaches as SpecialMesh children or MeshPart MeshId/TextureID populate.
-- A player joining mid-recording often captures with shape=Block parts and
-- no meshId; ~1 s later the engine fills in the FileMesh. This sweep catches
-- that and enqueues the now-available asset ids. Cheap: _enqueueAsset
-- dedupes via EXTRACTED + Q.byId so re-calling for already-seen ids is a
-- no-op.
--
-- Settled flag: after 3 consecutive empty rescans (no new content arrived
-- on any of this player's existing refs) we declare content "settled" and
-- stop rescanning that player. This eliminates the ~1 Hz frame stutter the
-- user reported in 1.9.9 — partInfo() does ~15 pcall'd property reads per
-- part, so 4 players × 20 parts × 15 pcalls = ~1200 pcalls/sec spent
-- looking for content that arrived seconds ago and isn't going to change.
-- The flag is reset on respawn so a swapped Character is re-scanned.
-- Compare two partInfo asset fingerprints. Returns true if `new` carries any
-- asset id that differs from `old` — covers BOTH "content arrived where there
-- was none" (late mesh streaming) AND "content changed value" (mid-game skin /
-- mesh swap; the game hands a player a new texture on the same part). The old
-- version only caught the former, so skin swaps after the rig settled were
-- silently missed and never extracted.
local function _decalsKey(info)
    if not (info and info.decals) then return "" end
    local parts = {}
    for _, d in ipairs(info.decals) do parts[#parts + 1] = tostring(d.texture) end
    table.sort(parts)
    return table.concat(parts, "|")
end
local function _assetFingerprintChanged(old, new)
    if not old then return true end
    if (new.meshId    or "") ~= (old.meshId    or "") then return true end
    if (new.textureId or "") ~= (old.textureId or "") then return true end
    if (new.colorMap  or "") ~= (old.colorMap  or "") then return true end
    if _decalsKey(new) ~= _decalsKey(old) then return true end
    return false
end

function Tracker:_rescanExistingAssets(entry, debugLog)
    if not EXTRACT_OK then return end
    if entry.rescanSettled then return end
    -- Re-collect CharacterMesh overrides every tick so a mid-game add/swap
    -- is caught AND so the rebuild below doesn't erase the override that
    -- captureRig applied (partInfo() called on a Block body part returns no
    -- mesh, which would otherwise overwrite entry.rig.parts[i] with a
    -- meshless record). char comes from entry.char (set at ensure/respawn).
    local cmOverrides = entry.char and collectCharacterMeshOverrides(entry.char) or {}
    local foundNew = false
    for i, r in ipairs(entry.refs) do
        local inst = r.inst
        if inst and inst.Parent and inst:IsA("BasePart") then
            local old = entry.rig.parts[i]
            local oldName = (old and old.name) or r.name
            local new = partInfo(inst, oldName)
            -- Re-apply CharacterMesh override on the freshly-built record so
            -- the body part keeps its sculpted mesh through every rescan tick.
            local o = cmOverrides[new.name]
            if o then applyCharacterMeshOverride(new, o) end
            if _assetFingerprintChanged(old, new) then
                -- only counts as "new work" (resets the settle counter) when
                -- the new fingerprint actually carries an asset id we might
                -- need; a part losing its texture shouldn't keep us scanning.
                local hasAsset = new.meshId or new.textureId or new.colorMap
                    or (new.decals and #new.decals > 0)
                if hasAsset then foundNew = true end
                if debugLog then
                    debugLog(fmt("uid=%d part[%d] %s asset changed "
                        .. "(mesh=%s tex=%s colorMap=%s) — re-extracting",
                        entry.uid, i - 1, new.name,
                        tostring(new.meshId), tostring(new.textureId),
                        tostring(new.colorMap)))
                end
                entry.rig.parts[i] = new
                -- ROCORDER/4: appearance changed mid-recording. Re-declare the
                -- slot so the change is IN the stream at the time it happened
                -- (v3 only ever wrote the final state, at Stop, so a mid-game
                -- skin swap was invisible and unrecoverable after a crash).
                entry.declSlots[i] = true
                enqueuePartAssets(inst, new, entry.uid, entry.displayName)
            end
        end
    end
    if foundNew then
        entry.consecutiveEmptyRescans = 0
    else
        local n = (entry.consecutiveEmptyRescans or 0) + 1
        entry.consecutiveEmptyRescans = n
        if n >= 3 then
            entry.rescanSettled = true
            if debugLog then
                debugLog(fmt("uid=%d asset rescan settled (no new content "
                    .. "for 3 consecutive scans)", entry.uid))
            end
        end
    end
end

-- Re-read the player's Shirt / Pants / ShirtGraphic templates and re-enqueue
-- if they changed. Clothing was previously enqueued only once at ENSURE, so a
-- mid-game clothing swap (round start hands everyone a uniform, etc.) was
-- never picked up. This is cheap (a handful of property reads), so it runs
-- every throttled tick regardless of the part-rescan settle state.
function Tracker:_rescanClothing(entry, char, debugLog)
    if not EXTRACT_OK or not char then return end
    local cur = {}
    for _, inst in ipairs(char:GetChildren()) do
        if inst:IsA("Shirt") then
            local t = inst.ShirtTemplate; if t ~= "" then cur.shirt = t end
        elseif inst:IsA("Pants") then
            local t = inst.PantsTemplate; if t ~= "" then cur.pants = t end
        elseif inst:IsA("ShirtGraphic") then
            local t = inst.Graphic; if t ~= "" then cur.tshirt = t end
        end
    end
    local function key(c)
        if not c then return "" end
        return table.concat({ tostring(c.shirt or ""), tostring(c.pants or ""),
            tostring(c.tshirt or "") }, "|")
    end
    if key(cur) ~= key(entry.rig.clothing) then
        if debugLog then
            debugLog(fmt("uid=%d clothing changed (shirt=%s pants=%s tshirt=%s) "
                .. "— re-extracting", entry.uid, tostring(cur.shirt),
                tostring(cur.pants), tostring(cur.tshirt)))
        end
        entry.rig.clothing = cur
        enqueueClothing(cur, entry.uid, entry.displayName)
    end
end

----------------------------------------------------------------
-- Per-part presence spans (1.20.0) — the "lifetime" feature.
--
-- A part isn't necessarily present for the whole of its rig's life: tools
-- get equipped/unequipped, and a POV viewmodel re-welds a fresh gun on every
-- weapon swap (the old gun's parts are destroyed, new ones attach). Without
-- presence tracking the importer kept every part visible forever — dead
-- players' accessories lingered and every gun the player ever held floated
-- in the scene at its last position.
--
-- We record, per part, the [from, to] time windows during which it actually
-- existed. The importer keyframes hide_viewport + hide_render from these so a
-- part vanishes (in viewport AND render) the moment it's destroyed.
--
-- PART_SETTLE: a freshly-appeared part is WITHHELD for this long. Gun parts
-- stream in + weld over ~0.3 s; capturing that transient shows a scatter of
-- unwelded meshes snapping together. Withholding the slot hides the assembly
-- and the gun simply pops in complete. Parts that vanish before the settle
-- elapses never enter the file at all (pure assembly flicker).
--
-- ============================================================
-- [2.4.2/SPANEDGE]  THE SPAN AND THE COLUMNS ARE ONE FACT.
--
-- THE DEFECT, MEASURED on the delivered artifact (rivGAP300, uid 1182978458,
-- .rig.json revision 6): the revision declares fromT 366.4738 -> frame 10995,
-- its partSpans all start at 367.59728 -> frame 11029, and the .rec columns
-- resume at frame 11024. The sidecar said HIDDEN on five frames for which the
-- stream carries a pose, and the importer honours the sidecar. That file is a
-- ROCORDER/3 recording and the 0.166 s decomposes exactly:
--     0.12000  PART_SETTLE, added to the span open time
--     0.04628  the G15 two-clock skew (frames stamped with the SCHEDULED slot
--              time, spans with the ACTUAL heartbeat time). G15 fixed that
--              half in 2.0.0; ONE clock now stamps both.
-- The settle half was still live here, and it is worse now than it was then:
-- with the radius rule ([2.3.0/RADIUS]) EVERY return from scope re-opens every
-- slot's span through this function, so a curiosity on one respawn became a
-- defect on every single return.
--
-- THE RULE, and it is checkable by decoding rather than by reading this
-- comment: for every slot, the frames the partSpans ADMIT must be exactly the
-- frames on which that slot EMITS A COLUMN. The importer's convention is
-- `f_start = round(from*fps)+1` and `f_end = round(to*fps)+1` EXCLUSIVE
-- (rocorder_importer `_windows_to_frame_intervals`), so that means:
--     open  at the sample time of the FIRST frame carrying the column
--     close at the sample time of the FIRST frame that does NOT carry it
-- Both are `self.currentT` at the tick the transition is detected — which is
-- what this function now writes, with no offset on either side.
--
-- WHERE PART_SETTLE WENT. It is no longer an offset on the span; it is a HOLD
-- on the SLOT, applied in `_entityRecord` (grep `partSettleUntil`). While the
-- hold is running the slot is reported ABSENT: no presence bit, no column, no
-- span. When it expires the slot goes present and the span opens on the SAME
-- tick as its first column. The transient is still not in the recording — it
-- is now not in it in EITHER place, instead of being in the stream and denied
-- by the sidecar.
--
-- The hold arms ONCE per slot per revision, on the slot's FIRST presence.
-- A RE-open never settles, and that is not a shortcut: within a revision
-- `refs[i].inst` is never reassigned (`_appendNewParts` only APPENDS, and a
-- respawn builds a whole new ref list through `_initSpans`), so a slot that
-- was present, went absent and came back is the SAME Instance. It is already
-- assembled; there is no transient to hide and four frames of real motion to
-- lose. Parts present at life start are marked `everPresent` by `_initSpans`
-- and have never settled.
--
-- REJECTED ALTERNATIVE: leave PART_SETTLE as a span offset and teach the
-- IMPORTER to widen a span back out to its data. The importer already clamps
-- a span that is WIDER than the data ([2.1.1/KEYCLAMP]); widening a NARROWER
-- one would make the sidecar advisory in both directions, i.e. would delete
-- the lifetime feature while leaving it in the file. It also puts the fix in
-- the component that cannot see why the span is short.
-- ============================================================
local PART_SETTLE = 0.12

-- Open/close a part's presence span on a present<->absent transition. Also
-- maintains entry.partLost[i] (previously only updated when debugLog was on).
-- [2.4.2/SPANEDGE] Both edges are `self.currentT` — the tick the transition is
-- detected — and neither carries an offset. See the block above for why.
function Tracker:_updateSpan(entry, i, lost)
    if entry.partLost[i] == lost then return end
    entry.partSpans    = entry.partSpans or {}
    entry.partSpanOpen = entry.partSpanOpen or {}
    if not lost then
        -- Becoming present: open the span at THIS tick, the same tick that
        -- carries the slot's first column. Any settle has already been served
        -- as a hold in _entityRecord, during which no column was written.
        entry.partSpanOpen[i] = self.currentT or 0
    else
        -- Becoming absent: close the open span at THIS tick — the first tick
        -- that does NOT carry the column, which is the importer's exclusive
        -- `f_end`. A span that never contained a frame (open == close) is
        -- dropped rather than written as an empty window.
        local openAt = entry.partSpanOpen[i]
        if openAt ~= nil then
            local closeAt = self.currentT or 0
            if closeAt > openAt then
                local spans = entry.partSpans[i]
                if not spans then spans = {}; entry.partSpans[i] = spans end
                spans[#spans + 1] = { f = openAt, t = closeAt }
            end
            entry.partSpanOpen[i] = nil
        end
    end
    entry.partLost[i] = lost
end

-- Initialise span state for a freshly-built ref list. Parts present at life
-- start get a span opened at lifeFromT with NO settle (they should show from
-- the first frame); absent refs wait for _updateSpan to open theirs if/when
-- they appear, and serve the [2.4.2/SPANEDGE] hold first if that is their
-- FIRST presence in this revision.
function Tracker:_initSpans(entry, refs, encode)
    entry.partSpans    = {}
    entry.partSpanOpen = {}
    -- [2.4.2/SPANEDGE] Per-revision, per-slot settle state. Reset here with
    -- everything else that is scoped to a revision, so a respawn cannot
    -- inherit a hold armed by the previous life.
    --   everPresent[i]     this slot has been present at least once
    --   partSettleUntil[i] the tick time at which its hold expires
    entry.everPresent     = {}
    entry.partSettleUntil = {}
    -- ROCORDER/4 slot table. A fresh ref list IS a fresh revision: every
    -- Instance in it is new (a respawn builds new Instances), so slot
    -- numbering restarts at 0 and the frame carries the revision id.
    --
    -- Why per-revision and not one monotonic table per uid: bitmap width.
    -- MEASURED on Rivals — 11,444 revision-slots over 422 revisions = 27.1
    -- slots per revision, but over 66 players = 173.4 slots per player. A
    -- per-player table needs a 22-byte presence bitmap on every frame where a
    -- per-revision table needs 4. Same identity guarantee, 5.5x the cost.
    entry.slotOf    = {}     -- live Instance -> slot (1-based internally)
    entry.declSlots = {}     -- slots awaiting a #P declaration
    entry.declRev   = true   -- revision awaiting an #E declaration
    entry.declJoints = true  -- joint graph awaiting a #J declaration
    -- [2.2.0/EMITTED] — THE STRUCTURAL HALF OF THE D-A FIX.
    -- `emitted[i]` is true once a pose for slot i has actually been written
    -- into a frame line of the CURRENT file for the CURRENT revision. The
    -- `unchanged` bit is defined against "my previous emitted frame", so this
    -- is the only state that may license it. Everything else that was being
    -- used as a proxy is a lie at exactly one moment:
    --   * entry.last[i] is primed BELOW, before any frame exists, so
    --     `s ~= entry.last[i]` is false on the first frame of a life.
    --   * entry.partLost[i] is set false BELOW for the same reason, so the
    --     `partLost ~= false` guard added for appended slots does not fire.
    -- Together those made EVERY slot of a brand-new life report changed=false
    -- on its first frame. The only thing that saved the file was
    -- Session:writeFrame forcing a full row when `entSeen[uid] ~= e.rev` —
    -- i.e. the format's correctness rested entirely on the revision counter
    -- having advanced. When it did not (D-B), the row was elided to nothing
    -- and 1567 frames became undecodable. `emitted` removes that coupling:
    -- a slot that has never been written is `changed` no matter what any
    -- other bookkeeping says.
    entry.emitted   = {}
    -- [2.5.0/JOINTS] The joint index space is scoped to the revision exactly
    -- as the slot space is, and for the same reason: a respawn builds new
    -- Motor6D Instances, so joint 5 of life 1 and joint 5 of life 2 are
    -- different joints. Clearing these here is what makes the first frame of a
    -- new life write a FULL joint row — `jEmitted` empty means every joint is
    -- `changed`, which is [2.2.0/EMITTED]'s rule one, in the joint space.
    entry.jEmitted  = {}
    entry.jLast     = {}
    entry.jLost     = {}
    for i, r in ipairs(refs) do
        if r.inst then
            entry.known[r.inst] = true
            entry.slotOf[r.inst] = i
        end
        entry.declSlots[i] = true
        local present = r.inst and r.inst:IsA("BasePart")
        entry.last[i] = present and encode(r.inst.CFrame) or "0,0,0,0,0,0,1"
        if present then
            entry.partLost[i]    = false
            entry.partSpanOpen[i] = entry.lifeFromT or 0
            -- [2.4.2/SPANEDGE] Present at life start = already assembled.
            -- Marking it here is what keeps the settle hold off the respawn
            -- path, which has never settled and must not start.
            entry.everPresent[i] = true
        else
            entry.partLost[i]    = true
        end
    end
end

-- Close the entry's current revision and open the next one. Called from every
-- path that rebuilds a ref list (respawn, viewmodel Model swap, viewmodel
-- weapon-swap rebuild). The CLOSE is recorded so it reaches the stream even if
-- the client dies before Stop.
function Tracker:_rollRevision(entry, closeT)
    local r = entry.rev or 0
    -- Every caller pushes the closing life into lifeHistory immediately before
    -- calling us, so stamp it with the revision id the frames were tagged with.
    local h = entry.lifeHistory
    if h and h[#h] then h[#h].rev = r end
    -- 2.2.0: the close goes on the TRACKER queue, not the entry. An entry that
    -- is destroyed between the roll and the next drain (self-heal, static
    -- rejection, Tracker:reset) used to take its pending `#C` with it, leaving
    -- a revision the stream never closes. Queueing on the tracker makes the
    -- close survive the entry, which is the whole point of a close.
    if entry.declared then
        self.pendingClose[#self.pendingClose + 1] =
            { u = entry.uid, r = r, t = math.max(0, closeT or self.currentT or 0) }
    end
    entry.declared = false      -- the NEW revision has not been announced yet
    -- The ledger is the single source of truth for "what may open next". Take
    -- the new id FROM it rather than computing r+1 independently — two
    -- counters that agree by construction cannot drift apart.
    entry.rev = self:_openRev(entry.uid)
    if entry.rev <= r then
        -- Unreachable by construction; loud rather than silent because a
        -- revision id going backwards is exactly D-B.
        entry.rev = r + 1
        self.revLedger[entry.uid] = r + 2
    end
end

-- Drain every pending declaration into `sink(tag, table)`. Called by the
-- heartbeat immediately after Tracker:snapshot and BEFORE the frame line is
-- written, so a slot is always declared before any frame references it.
-- `sink` is Session:writeRecord.
function Tracker:drainDeclarations(sink)
    -- Closes first, and from the TRACKER queue, so a revision closed by an
    -- entry that no longer exists still reaches the stream. Draining these
    -- before the `#E`s below also guarantees the file never contains a second
    -- `#E` for a uid whose previous revision has not yet been closed.
    if #self.pendingClose > 0 then
        for _, c in ipairs(self.pendingClose) do
            sink("C", { u = c.u, r = c.r, t = math.max(0, c.t or 0) })
        end
        table.clear(self.pendingClose)
    end
    for _, e in pairs(self.tracked) do
        if e.declRev then
            sink("E", {
                u   = e.uid,
                r   = e.rev or 0,
                t   = math.max(0, e.lifeFromT or 0),
                -- `k` is the entity KIND. 2.3.0 adds the discovered kinds
                -- ("rig" | "skinned" | "vehicle" | "assembly"); a reader that
                -- does not know them still decodes every frame, because `k` has
                -- never been load-bearing for decoding — it is what an importer
                -- uses to choose a collection.
                k   = e.subjectKind
                      or (e.isViewmodel and "viewmodel" or "player"),
                rt  = e.rig.rigType,
                n   = e.rig.name,
                d   = e.displayName,
                src = e.rig.sourcePath,
            })
            e.declRev = nil
            -- The stream now contains this revision's `#E`, so a later close
            -- for it is meaningful. Nothing else may set this.
            e.declared = true
        end
        if e.declSlots and next(e.declSlots) ~= nil then
            local idx = {}
            local dropped = 0
            for i in pairs(e.declSlots) do
                if e.rig.parts[i] ~= nil then idx[#idx + 1] = i
                else dropped += 1 end
            end
            if dropped > 0 then
                -- REPLAY_STATUS 3.10: this used to drop a pending slot whose
                -- rig.parts[i] was nil and then clear declSlots wholesale,
                -- with no counter — "a module detecting its own inconsistency
                -- and proceeding anyway". Unreachable today; now it is at
                -- least COUNTED and re-queued rather than lost.
                self.declDropped = (self.declDropped or 0) + dropped
            end
            table.sort(idx)
            local runStart, prev
            local function flushRun(a, b)
                local ps = {}
                for i = a, b do ps[#ps + 1] = e.rig.parts[i] end
                sink("P", { u = e.uid, r = e.rev or 0,
                            t = math.max(0, self.currentT or 0),
                            f = a - 1, p = ps })
            end
            for _, i in ipairs(idx) do
                if runStart == nil then runStart = i
                elseif i ~= prev + 1 then flushRun(runStart, prev); runStart = i end
                prev = i
            end
            if runStart then flushRun(runStart, prev) end
            -- Re-queue anything that could not be declared this pass instead of
            -- clearing wholesale; it will declare on a later tick once
            -- rig.parts[i] exists. Declaration ALWAYS precedes the frame that
            -- references a slot, and an undeclarable slot has no rig.parts
            -- entry, so it also has no ref and no frame column.
            local requeue = {}
            for i in pairs(e.declSlots) do
                if e.rig.parts[i] == nil then requeue[i] = true end
            end
            e.declSlots = requeue
        end
        if e.declJoints then
            sink("J", { u = e.uid, r = e.rev or 0,
                        t = math.max(0, self.currentT or 0),
                        j = e.rig.joints or {} })
            e.declJoints = nil
        end
    end
    -- ANNOTATIONS LAST. `#R` and `#O` describe an entity the reader has
    -- already been told about, and draining them after the declarations keeps
    -- that true even on the tick a subject is created and immediately enters
    -- scope. They are the last thing written before the frame line.
    if #self.annot > 0 then
        for _, a in ipairs(self.annot) do sink(a.tag, a.obj) end
        table.clear(self.annot)
    end
end

-- Force a full re-declaration of every tracked entity's CURRENT revision.
-- Called at rec:Start, because the Tracker survives across recordings (Instant
-- Replay) and a new .rec file has none of the earlier file's declarations.
function Tracker:redeclareAll()
    -- Closes queued while the PREVIOUS file was open are not ours to log — the
    -- revision they close was never opened in this file. Dropped here, once,
    -- rather than per-entry (2.2.0 moved the queue onto the tracker).
    table.clear(self.pendingClose)
    -- Annotations queued while the PREVIOUS file was open describe transitions
    -- that file recorded. Carrying them forward would put an `#R` "left scope"
    -- into a file that never showed the entity in scope. Dropped for the same
    -- reason the closes are — and a subject that is still in scope re-announces
    -- itself below.
    table.clear(self.annot)
    -- Lives retired while the PREVIOUS file was open belong to revisions that
    -- file declared. The new file will not declare them, so its .rig.json must
    -- not describe them. (The revision LEDGER deliberately does NOT reset: ids
    -- staying monotonic across files costs nothing and removes a whole class
    -- of collision.)
    self.retired = {}
    for _, e in pairs(self.tracked) do
        e.declRev, e.declJoints = true, true
        -- The NEW file has not announced this revision yet. Without this a
        -- retire in the first ticks of file 2 would queue a `#C` for a `#E`
        -- that only ever appeared in file 1.
        e.declared  = false
        e.declSlots = e.declSlots or {}
        for i = 1, #(e.rig.parts or {}) do e.declSlots[i] = true end
        -- A new file has none of the old file's frames, so nothing has been
        -- emitted into it yet. Clearing `emitted` is what makes the first
        -- frame of every file spell every present slot out in full — the same
        -- guarantee `forceFull` gives, stated at the slot level where the
        -- format rule is actually written.
        e.emitted = {}
        -- 2.3.0: a subject that is in scope at the moment a new file opens has
        -- an `#R` enter record in the OLD file only. Re-announce it, so every
        -- file is self-describing about why its entities are there — the same
        -- property `redeclareAll` gives the declarations.
        if e.isSubject and e.inScope then
            self:_annot("R", {
                u = e.uid, r = e.rev or 0,
                t = math.max(0, self.currentT or 0),
                i = true, d = e.lastDist, w = "seed",
            })
        end
    end
end

-- Build a parts-aligned array of presence spans for serialization. Each entry
-- is a list of spans; a span is {from} (still open — visible to the end of the
-- recording) or {from, to} (closed). closeT closes any still-open span at that
-- time (use the life's toT when closing a life); pass nil for the live life so
-- open spans stay open. Non-mutating — safe to call from rigData mid-IR.
function Tracker:_spansSnapshot(entry, closeT)
    local out = {}
    local refs = entry.refs or {}
    for i = 1, #refs do
        local list = {}
        for _, s in ipairs((entry.partSpans or {})[i] or {}) do
            list[#list + 1] = { s.f, s.t }
        end
        local openAt = (entry.partSpanOpen or {})[i]
        if openAt ~= nil then
            if closeT == nil then
                list[#list + 1] = { openAt }            -- open to end
            elseif closeT > openAt then
                list[#list + 1] = { openAt, closeT }    -- closed at life end
            end
        end
        out[i] = list
    end
    return out
end

-- Rebuild the part references after a respawn (new Character = new Instances).
-- Re-captures the new character, then re-points each existing index's `inst`
-- by name so frame indices stay aligned; genuinely new parts are appended.
-- Respawn → close current life, start a new one. Each life carries its own
-- rig (parts, joints, clothing, charMeshes, externalParts), refs, and
-- per-life state. The importer reads `revisions[]` from rig.json and builds
-- ONE armature per life, each in its own sub-collection, with visibility
-- keyframed to its [fromT, toT] window.
--
-- The old behaviour (re-point refs by name into the same rig) merged every
-- life's parts into a single armature — accessories from a previous life
-- stayed in the rig forever and the new life's accessories were appended on
-- top, producing the "messy single rig with everything" the user reported.
function Tracker:_rebuildRefs(entry, player, encode, debugLog)
    -- [2.5.0/JOINTS] the third return is the index-parallel Motor6D list.
    local ok, newRig, newRefs, newJInsts = pcall(captureRig, player)
    if not ok or not newRig or not newRefs then return end

    -- Snapshot the closing life into history (with its parts' presence spans
    -- closed at the death time).
    local closeT = self.currentT or (entry.lifeFromT or 0)
    local closedLife = {
        fromT          = entry.lifeFromT or 0,
        toT            = closeT,
        rigType        = entry.rig.rigType,
        parts          = entry.rig.parts,
        partSpans      = self:_spansSnapshot(entry, closeT),
        joints         = entry.rig.joints,
        clothing       = entry.rig.clothing,
        characterMeshes = entry.rig.characterMeshes,
        externalParts  = entry.rig.externalParts,
        bindPose       = entry.rig.bindPose,
    }
    entry.lifeHistory = entry.lifeHistory or {}
    entry.lifeHistory[#entry.lifeHistory + 1] = closedLife
    self:_rollRevision(entry, closeT)

    -- Fresh state for the new life.
    entry.rig         = newRig
    entry.jointInsts  = newJInsts   -- [2.5.0/JOINTS]
    entry.refs        = newRefs
    entry.last        = {}
    entry.known       = {}
    entry.partLost    = {}
    entry.char        = player.Character
    entry.lifeFromT   = self.currentT or 0
    entry.rescanSettled = false
    entry.consecutiveEmptyRescans = 0
    -- [2.4.3/JOINTRETRY] The retry budget is PER LIFE. This is the path with
    -- no readiness gate — `captureRig` runs the instant the Character identity
    -- changes, before Roblox has welded the Motor6Ds — so it is precisely the
    -- life that needs a fresh budget.
    entry.jointRetries = 0
    self:_initSpans(entry, newRefs, encode)

    -- Enqueue assets for the new life (the closed life's assets are already
    -- extracted / cached; new life may have different mesh/clothing).
    if EXTRACT_OK then
        local dn = entry.displayName
        for i, r in ipairs(newRefs) do
            if r.inst then enqueuePartAssets(r.inst, newRig.parts[i], entry.uid, dn) end
        end
        enqueueClothing(newRig.clothing, entry.uid, dn)
        _applyBodyComposite(player.Character, newRig, entry.uid, _G.ROCORDER_CURRENT_DBG)
    end

    if debugLog then
        debugLog(fmt("uid=%d respawn — life %d closed at t=%.2fs, life %d "
            .. "started (%d parts, rigType=%s)",
            entry.uid, #entry.lifeHistory, closedLife.toT,
            #entry.lifeHistory + 1, #newRefs, newRig.rigType))
    end
end

function Tracker:ensure(player, encode, debugLog)
    local uid = player.UserId
    if self.tracked[uid] then return self.tracked[uid] end
    local char = player.Character
    if not char then return nil end

    -- Readiness gate: don't capture a half-loaded character. If we capture
    -- before the Motor6Ds exist we get rigType=Custom / joints=0 and every
    -- part piles at the origin (the broken-player bug). Wait until the rig
    -- exists, with a short grace fallback for genuinely jointless models.
    local firstSeen = self.pending[uid]
    if not firstSeen then firstSeen = os.clock(); self.pending[uid] = firstSeen end
    local hrp = char:FindFirstChild("HumanoidRootPart")
    local hasMotor = char:FindFirstChildWhichIsA("Motor6D", true) ~= nil
    if not (hrp and (hasMotor or (os.clock() - firstSeen) > 2.0)) then
        return nil  -- try again next tick
    end

    -- [2.5.0/JOINTS] the third return is the index-parallel Motor6D list.
    local ok, rig, refs, jointInsts = pcall(captureRig, player)
    if not ok or not rig then
        if debugLog then
            debugLog(fmt("captureRig FAILED for uid=%d (%s) err=%s",
                uid, player.Name, tostring(rig)))
        end
        return nil
    end
    self.pending[uid] = nil
    local entry = {
        uid = uid,
        displayName = player.DisplayName or player.Name,
        rig = rig, refs = refs, last = {},
        -- [2.5.0/JOINTS] index-parallel to rig.joints, never inside it.
        jointInsts = jointInsts,
        char = player.Character, known = {},
        ticks = 0, culledTicks = 0,
        hadChar = true, partLost = {}, rangeIn = true,
        lastScanClock = os.clock(),
        -- Per-life history. Each life is a closed rig snapshot with its time
        -- window [fromT, toT]. The CURRENT life is implicit (entry.rig is its
        -- live state, fromT is on the entry). On respawn the live rig is
        -- snapshotted into lifeHistory and a fresh life starts.
        lifeFromT      = self.currentT or 0,
        lifeHistory    = {},
        -- ROCORDER/4 revision counter. Taken from the tracker ledger, NEVER
        -- hardcoded to 0: if this uid was tracked and dropped earlier in the
        -- session, reusing 0 would put a second slot table under a key the
        -- stream has already used. That is D-B (2.2.0).
        rev            = self:_openRev(uid),
    }
    self:_initSpans(entry, refs, encode)
    self.tracked[uid] = entry

    -- Enqueue every asset for the global extractor worker. The worker pops
    -- one at a time when frame health is good, so there are no spikes from
    -- a flood of player joins (e.g. during a long Instant Replay session).
    if EXTRACT_OK then
        local displayName = player.DisplayName or player.Name
        for i, r in ipairs(refs) do
            if r.inst then
                enqueuePartAssets(r.inst, rig.parts[i], uid, displayName)
            end
        end
        enqueueClothing(rig.clothing, uid, displayName)
        _applyBodyComposite(player.Character, rig, uid, _G.ROCORDER_CURRENT_DBG)
        -- Engine-deformed layered garments (async; mutates rig.parts entries
        -- with deformedGeom before rig.json is written at save time).
        captureDeformedGarments(player, player.Character, rig, refs,
            _G.ROCORDER_CURRENT_DBG)
    end

    if debugLog then
        local meshes = 0
        for _, p in ipairs(rig.parts) do if p.meshId then meshes += 1 end end
        debugLog(fmt("ENSURE uid=%d name=%s display=%s rigType=%s parts=%d joints=%d meshes=%d",
            uid, player.Name, player.DisplayName, rig.rigType,
            #rig.parts, #rig.joints, meshes))
        local lines = {}
        for i, p in ipairs(rig.parts) do
            lines[#lines+1] = fmt(
                "  [%d] %s class=%s shape=%s%s transparency=%.3f%s%s%s%s",
                i-1, p.name, p.className or "?", p.shape or "?",
                p.meshType and ("(" .. p.meshType .. ")") or "",
                p.transparency or 0,
                p.meshId and (" mesh=" .. p.meshId) or "",
                p.textureId and (" tex=" .. p.textureId) or "",
                p.colorMap and (" colorMap=" .. p.colorMap) or "",
                p.decals and (" decals=" .. #p.decals) or "")
        end
        debugLog("  parts:\n" .. table.concat(lines, "\n"))
        if rig.clothing then
            debugLog(fmt("  clothing: shirt=%s pants=%s tshirt=%s",
                tostring(rig.clothing.shirt), tostring(rig.clothing.pants),
                tostring(rig.clothing.tshirt)))
        end
    end
    return entry
end

-- [2.3.0/DISCOVER]  Ensure a discovered subject. Deliberately the same shape as
-- Tracker:ensure so a subject shares every piece of tracker plumbing players
-- already use — declarations, presence spans, revisions, rigData.
--
-- The uid comes from `self.subjectUid[seed]` and NEVER from anything that can
-- change while the recording runs. That map is what makes "same slot on
-- return" true: a subject that leaves the radius, goes dormant for thirty
-- seconds and comes back is the same uid, the same revision, and the same slot
-- table. If it were keyed on AssemblyRootPart, sitting in the car would rename
-- the car; if it were keyed on the Model, a game that reparents its NPCs would
-- split one NPC into three armatures in Blender.
function Tracker:ensureSubject(cand, encode, debugLog)
    local seed = cand.seed
    if seed == nil or seed.Parent == nil then return nil end
    local uid = self.subjectUid[seed]
    if uid and self.tracked[uid] then
        local e = self.tracked[uid]
        e.lastCand = cand
        return e
    end
    if uid == nil then
        uid = self.subjectNextUid
        self.subjectNextUid = self.subjectNextUid - 1
        self.subjectUid[seed] = uid
    end

    -- [2.5.0/JOINTS] the third return is the index-parallel Motor6D list.
    local ok, rig, refs, jointInsts = pcall(Subjects.captureRig, cand, uid)
    if not ok or not rig or #rig.parts == 0 then
        if debugLog then
            debugLog(fmt("SUBJECT capture FAILED for %s (%s): %s",
                cand.path, cand.kind, tostring(rig)))
        end
        return nil
    end

    local entry = {
        uid = uid,
        displayName = cand.name,
        rig = rig, refs = refs, last = {},
        -- [2.5.0/JOINTS] index-parallel to rig.joints, never inside it.
        jointInsts = jointInsts,
        char = cand.anchor, known = {},
        ticks = 0, culledTicks = 0,
        hadChar = true, partLost = {}, rangeIn = true,
        lastScanClock = os.clock(),
        lifeFromT   = self.currentT or 0,
        lifeHistory = {},
        rev         = self:_openRev(uid),
        -- 2.3.0 subject fields.
        isSubject   = true,
        subjectKind = cand.kind,
        scopeAnchor = refs[1] and refs[1].inst or seed,
        seed        = seed,
        lastCand    = cand,
        -- A subject is born OUT of scope and is put into scope by the first
        -- _radiusVerdict, so its `#R` enter record always exists in the file.
        -- Being born "in scope" would leave the first appearance unexplained,
        -- which is the inference this whole record type exists to remove.
        inScope     = false,
    }
    if cand.seats and #cand.seats > 0 then
        entry.seats = {}
        for _, s in ipairs(cand.seats) do
            -- `last` is deliberately ABSENT rather than false: the first
            -- _seatWatch compares `occ ~= s.last`, and seeding it with `false`
            -- would emit a spurious "vacated" #O on tick one for every empty
            -- seat in the world.
            entry.seats[#entry.seats + 1] = { inst = s.inst, slot = s.slot }
        end
    end
    self:_initSpans(entry, refs, encode)
    self.tracked[uid] = entry
    self.subjectsSeen += 1

    if EXTRACT_OK then
        for i, r in ipairs(refs) do
            if r.inst then enqueuePartAssets(r.inst, rig.parts[i], uid, cand.name) end
        end
    end
    if debugLog then
        debugLog(fmt("SUBJECT uid=%d kind=%s name=%s parts=%d joints=%d src=%s",
            uid, cand.kind, cand.name, #rig.parts, #(rig.joints or {}), cand.path))
    end
    return entry
end

-- [2.3.0/DISCOVER]  The discovery driver.
--
-- Runs Subjects.scan on an interval, inside its own coroutine, yielding every
-- 2,000 instances. It never runs inside a sample: the heartbeat only ever
-- STARTS it, and picks the result up on a later tick. Its wall cost is
-- MEASURED into `scanMs` and published in every `#H` record, because nobody
-- has ever measured a full workspace walk in a game this recorder will be
-- pointed at, and a guess here would be exactly the kind of number this
-- project keeps having to retract.
function Tracker:discoverTick(cfg, encode, debugLog)
    if cfg.SRC_SUBJECTS == false then return end
    local now = os.clock()
    if self.scanBusy then return end
    if now - self.scanAt < (cfg.DISCOVER_INTERVAL or 3.0) then return end
    self.scanAt = now
    self.scanBusy = true
    local me = self
    task.spawn(function()
        local t0 = os.clock()
        local ok, cands, stats = pcall(Subjects.scan, cfg, me.seedPos,
            function() task.wait() end)
        me.scanMs = (os.clock() - t0) * 1000
        me.scanCount += 1
        if not ok then
            me.scanBusy = false
            if debugLog then
                debugLog("*** DISCOVERY SCAN FAILED: " .. tostring(cands))
            end
            me.scanStats = { scanFailed = true, error = tostring(cands) }
            return
        end
        me.scanStats = stats
        -- Remember every seed's position so the next pass can tell a moving
        -- assembly from scenery without a second timed pass.
        local nextPos = {}
        for _, c in ipairs(cands) do
            local okp, p = pcall(function() return c.seed.Position end)
            if okp and p then nextPos[c.seed] = p end
        end
        me.seedPos = nextPos
        me.pendingCands = cands
        me.scanBusy = false
    end)
end

-- Apply the most recent scan result. Called from snapshot, on the sampling
-- thread, so entry creation is ordered against frame writing exactly like
-- Tracker:ensure is.
function Tracker:applyDiscovery(cfg, encode, debugLog)
    local cands = self.pendingCands
    if cands == nil then return end
    self.pendingCands = nil
    -- [2.4.0/NEARFIRST]  The selection rule lives in Subjects.rank, one place,
    -- so the offline harness drives the deciding function and not a copy of it.
    local me = self
    local admit, rank = Subjects.rank(cands, cfg, function(c)
        local u = me.subjectUid[c.seed]
        return u ~= nil and me.tracked[u] ~= nil
    end)
    self.rankStats = rank
    self.subjectsCapped += rank.capped
    self.subjectsDeferred = (self.subjectsDeferred or 0) + rank.deferred
    if rank.capped > 0 and debugLog then
        debugLog(fmt("*** SUBJECT CAP HIT: %d candidate(s) refused at "
            .. "MAX_SUBJECTS=%d. Nearest refused was %s studs away; farthest "
            .. "ADMITTED was %s. Raise Max Subjects or lower Capture Radius.",
            rank.capped, rank.maxSubjects,
            rank.cappedNearestStuds and fmt("%.1f", rank.cappedNearestStuds)
                or "unknown",
            rank.admittedFarthestStuds and fmt("%.1f", rank.admittedFarthestStuds)
                or "unknown"))
    end
    for _, c in ipairs(admit) do
        self:ensureSubject(c, encode, debugLog)
    end
    -- A subject whose SEED is gone is retired properly (revision closed, `#C`
    -- queued, id burned). A subject that merely fell out of the scan — which
    -- is what happens when it moves behind a streaming boundary — is left
    -- alone; the radius rule owns absence, and retiring on a scan miss would
    -- re-open the same identity churn 2.2.0 fixed.
    for uid, e in pairs(self.tracked) do
        if e.isSubject and (e.seed == nil or e.seed.Parent == nil) then
            if e.inScope then
                self:_setScope(e, false, nil, "gone", debugLog)
            end
            self:_retireEntry(uid, self.currentT, "subject seed destroyed", debugLog)
            if e.seed then self.subjectUid[e.seed] = nil end
        end
    end
end

-- Viewmodel: ensure / respawn. Parallel to player ensure + _rebuildRefs but
-- on a Model (not a Player). The viewmodel uses VIEWMODEL_UID as its key in
-- self.tracked so it shares all the existing Tracker plumbing — life
-- splits, snapshot rows, rigData output.
function Tracker:ensureViewmodel(vmodel, encode, debugLog)
    local entry = self.tracked[VIEWMODEL_UID]
    if entry and entry.char == vmodel then return entry end

    -- Either first sighting or a Model swap. Capture fresh.
    -- [2.5.0/JOINTS] the third return is the index-parallel Motor6D list.
    local rig, refs, jointInsts = captureViewmodelRig(vmodel)
    if not rig or not refs then return nil end

    if entry then
        -- Model swap = new life. Same shape as Tracker:_rebuildRefs.
        local closeT = self.currentT or (entry.lifeFromT or 0)
        local closedLife = {
            fromT          = entry.lifeFromT or 0,
            toT            = closeT,
            rigType        = entry.rig.rigType,
            parts          = entry.rig.parts,
            partSpans      = self:_spansSnapshot(entry, closeT),
            joints         = entry.rig.joints,
            isViewmodel    = true,
            sourcePath     = entry.rig.sourcePath,
        }
        entry.lifeHistory = entry.lifeHistory or {}
        entry.lifeHistory[#entry.lifeHistory + 1] = closedLife
        self:_rollRevision(entry, closeT)
        entry.rig         = rig
        entry.jointInsts  = jointInsts   -- [2.5.0/JOINTS]
        entry.refs        = refs
        entry.last        = {}
        entry.known       = {}
        entry.partLost    = {}
        entry.char        = vmodel
        entry.lifeFromT   = self.currentT or 0
        entry.rescanSettled = false
        entry.consecutiveEmptyRescans = 0
        if debugLog then
            debugLog(fmt("viewmodel swapped (%s) — life %d closed at t=%.2fs, "
                .. "life %d started (%d parts)",
                rig.sourcePath, #entry.lifeHistory, closedLife.toT,
                #entry.lifeHistory + 1, #refs))
        end
    else
        entry = {
            uid = VIEWMODEL_UID,
            displayName = "POV",
            rig = rig, refs = refs, last = {},
        -- [2.5.0/JOINTS] index-parallel to rig.joints, never inside it.
        jointInsts = jointInsts,
            char = vmodel, known = {},
            ticks = 0, culledTicks = 0,
            hadChar = true, partLost = {}, rangeIn = true,
            lastScanClock = os.clock(),
            lifeFromT   = self.currentT or 0,
            lifeHistory = {},
            isViewmodel = true,
            -- See Tracker:ensure. The viewmodel is the uid this matters for:
            -- it is the ONLY entity whose entry is ever destroyed and rebuilt
            -- (self-heal + static-template rejection), and hardcoding 0 here
            -- is precisely what produced D-A and D-B on the first live /4
            -- recording.
            rev         = self:_openRev(VIEWMODEL_UID),
        }
        self.tracked[VIEWMODEL_UID] = entry
        if debugLog then
            -- "life 1" is only true when this is genuinely the first entry for
            -- the uid. The old message said "life 1 started" on every rebuild,
            -- which is how a revision collision looked like normal operation
            -- in the debug log of the first live recording.
            debugLog(fmt("viewmodel detected at %s (%d parts, %d joints) "
                .. "— revision %d started%s", rig.sourcePath, #refs,
                #rig.joints, entry.rev,
                entry.rev > 0 and " (REBUILT after an earlier entry was "
                                  .. "retired; revision id continues, it does "
                                  .. "NOT restart)" or " — first sighting"))
        end
    end

    self:_initSpans(entry, refs, encode)
    entry.vmCoreRefs = {}
    for _, r in ipairs(refs) do
        if r.inst then entry.vmCoreRefs[#entry.vmCoreRefs + 1] = r.inst end
    end

    if EXTRACT_OK then
        for i, r in ipairs(refs) do
            if r.inst then
                enqueuePartAssets(r.inst, rig.parts[i], VIEWMODEL_UID, "POV")
            end
        end
    end
    return entry
end

-- Roll the viewmodel onto a new life by re-capturing its container's CURRENT
-- contents. Called when every part we were tracking has been destroyed —
-- Rivals (and most FPS games) tear down the entire hands+gun rig and build a
-- fresh one on every weapon swap. Locked onto the persistent container we'd
-- otherwise append each rebuild's parts forever (one Jun-01 test hit 218
-- parts in a single "life" after ~14 swaps). Splitting on rebuild gives each
-- weapon draw its own bounded rig in its own sub-collection — the same
-- per-life model players already use on respawn. Returns true if a fresh rig
-- was captured (false if the container is momentarily empty mid-teardown —
-- caller just waits for the next tick).
function Tracker:_viewmodelNewLife(entry, encode, debugLog)
    local container = entry.char
    if not container or not container.Parent then return false end
    -- [2.5.0/JOINTS] the third return is the index-parallel Motor6D list.
    local rig, refs, jointInsts = captureViewmodelRig(container)
    if not rig or not refs or #refs == 0 then return false end

    local closeT = self.currentT or (entry.lifeFromT or 0)
    entry.lifeHistory = entry.lifeHistory or {}
    entry.lifeHistory[#entry.lifeHistory + 1] = {
        fromT       = entry.lifeFromT or 0,
        toT         = closeT,
        rigType     = entry.rig.rigType,
        parts       = entry.rig.parts,
        partSpans   = self:_spansSnapshot(entry, closeT),
        joints      = entry.rig.joints,
        isViewmodel = true,
        sourcePath  = entry.rig.sourcePath,
    }
    self:_rollRevision(entry, closeT)
    entry.rig         = rig
    entry.jointInsts  = jointInsts   -- [2.5.0/JOINTS]
    entry.refs        = refs
    entry.last        = {}
    entry.known       = {}
    entry.partLost    = {}
    entry.lifeFromT   = self.currentT or 0
    entry.rescanSettled = false
    entry.consecutiveEmptyRescans = 0
    entry.jointRetries = 0          -- [2.4.3/JOINTRETRY] per-life budget
    self:_initSpans(entry, refs, encode)
    entry.vmCoreRefs = {}
    for _, r in ipairs(refs) do
        if r.inst then entry.vmCoreRefs[#entry.vmCoreRefs + 1] = r.inst end
    end
    if EXTRACT_OK then
        for i, r in ipairs(refs) do
            if r.inst then enqueuePartAssets(r.inst, rig.parts[i], VIEWMODEL_UID, "POV") end
        end
    end
    if debugLog then
        debugLog(fmt("viewmodel rebuilt (weapon swap) — life %d closed at "
            .. "t=%.2fs, life %d started (%d parts)",
            #entry.lifeHistory, closeT, #entry.lifeHistory + 1, #refs))
    end
    return true
end

-- Build one ROCORDER/4 entity record from an entry's current refs.
-- Returns nil if the entry has no slots.
--
--   present[i]  slot i's Instance still exists
--   changed[i]  present AND the encoded pose differs from what this entry
--               emitted in the PREVIOUS snapshot. The tracker only reports it;
--               the Session decides whether to act on it (ELIDE_UNCHANGED),
--               because the Instant Replay ring buffer must stay
--               self-contained and cannot carry a reference to a frame that
--               fell out of the window.
--   poses[i]    encoded pose, or nil when absent
--
-- v3 emitted `entry.last[i]` — a STALE cached pose — for a part that no longer
-- existed, forever, and told nobody (2,080 "LOST (using cache)" events in the
-- Rivals session, logged only to the debug file). MEASURED with
-- measure/v2_lost.py: those cached columns are 8.799% of every part-column in
-- that file, 76.0 MB. /4 marks the slot ABSENT in the presence bitmap and
-- writes nothing for it, which is both correct and smaller. A reader that
-- wants v3's behaviour can carry the last pose forward itself — the difference
-- is that now it KNOWS it is doing so.
function Tracker:_entityRecord(entry, encode, debugLog)
    local refs = entry.refs
    local n = #refs
    if n == 0 then return nil end
    local present, changed, poses = {}, {}, {}
    local flat = {}
    local nf, anyAbsent = 0, false
    local nowT = self.currentT or 0
    for i = 1, n do
        local pt = refs[i].inst
        local lost = not (pt and pt.Parent and pt:IsA("BasePart"))
        -- [2.4.2/SPANEDGE] THE SETTLE HOLD. PART_SETTLE used to shift the span
        -- open time forward while the column was already being written, so the
        -- sidecar denied frames the stream carried. It is a hold on the SLOT
        -- now: for the settle window after a slot's FIRST presence in this
        -- revision it is reported ABSENT, so no column and no span exist for
        -- the assembly transient — the same thing said once instead of two
        -- different things said in two places. A slot that has been present
        -- before (`everPresent`) is the same Instance coming back from a
        -- streaming/radius absence and is NOT held. Full reasoning at
        -- PART_SETTLE / Tracker:_updateSpan.
        if not lost and not (entry.everPresent or {})[i] then
            entry.everPresent     = entry.everPresent or {}
            entry.partSettleUntil = entry.partSettleUntil or {}
            local until_ = entry.partSettleUntil[i]
            if until_ == nil then
                until_ = nowT + PART_SETTLE
                entry.partSettleUntil[i] = until_
            end
            if nowT < until_ then
                lost = true                     -- withhold: no column, no span
            else
                entry.everPresent[i]     = true
                entry.partSettleUntil[i] = nil
            end
        end
        if lost then
            anyAbsent = true
            present[i] = false
            changed[i] = false
        else
            local s = encode(pt.CFrame)
            present[i] = true
            -- [2.2.0/EMITTED]
            -- FORMAT RULE: an `unchanged` bit may only be set for a slot that
            -- was PRESENT in this entity's previous emitted frame. Three ways
            -- that can be violated, and all three are closed here:
            --   1. the slot has never been emitted at all (first frame of a
            --      life, first frame of a file, slot appended mid-revision by
            --      _appendNewParts). `entry.emitted[i]` is the only honest
            --      record of this; `entry.last` and `entry.partLost` are both
            --      primed by _initSpans BEFORE any frame exists and so lie.
            --      This is D-A. See the block in _initSpans.
            --   2. the slot was ABSENT in the previous emitted frame and has
            --      returned. entry.partLost[i] still holds the PREVIOUS
            --      emitted state here — _updateSpan below is what advances it.
            --   3. the pose genuinely differs.
            changed[i] = (not entry.emitted[i])
                      or (entry.partLost[i] ~= false)
                      or (s ~= entry.last[i])
            entry.last[i] = s
            -- Marked here and not in Session:writeFrame because BOTH row forms
            -- define slot i for the reader afterwards: the full form spells
            -- every present slot out, the elided form writes the changed ones
            -- and carries the rest. Either way this record is going into a
            -- frame line, and after it slot i has a pose the reader holds.
            entry.emitted[i] = true
            poses[i] = s
            nf += 1; flat[nf] = s
        end
        if lost ~= entry.partLost[i] then
            if debugLog then
                -- [2.4.2/SPANEDGE] A slot inside its settle hold is not GONE —
                -- it has not arrived yet. Saying "GONE" there would be a third
                -- statement of the same fact, and a false one.
                local held = lost and (entry.partSettleUntil or {})[i] ~= nil
                debugLog(fmt("uid=%d slot[%d] %s %s", entry.uid, i - 1,
                    (entry.rig.parts[i] and entry.rig.parts[i].name) or "?",
                    held and fmt("SETTLING (withheld until t=%.3f)",
                                 (entry.partSettleUntil or {})[i])
                         or (lost and "GONE (column dropped, presence bit cleared)"
                                  or "REGAINED")))
            end
            self:_updateSpan(entry, i, lost)
        end
    end
    -- ----------------------------------------------------------------------
    -- [2.5.0/JOINTS]  THE JOINT SECTION.
    --
    -- Deliberately built with the SAME four mechanics as the part section
    -- above, on the joint index space instead of the slot space, because the
    -- brief for this feature was that a joint stream which cannot say WHICH
    -- joint, or which breaks when a subject leaves the radius and comes back,
    -- repeats the defect that took ten rounds to remove from the part stream:
    --
    --   identity   index into `#J`'s `j` array, held stable and append-only by
    --              Tracker:_mergeJoints [2.5.0/JIDENT].
    --   presence   jPresent[i], its own bitmap over the joint index space.
    --   emitted    jEmitted[i] — an `unchanged` bit may only be set for a
    --              joint that has actually been written. Same rule, same
    --              reason, same three violation paths as [2.2.0/EMITTED].
    --   the gap    a joint is PRESENT only when BOTH its endpoint slots are
    --              present in THIS frame. That covers a joint whose endpoint
    --              disappears INSIDE a frame this entity emits.
    --
    --              *** IT DOES NOT COVER THE RADIUS GAP, AND THIS COMMENT
    --              USED TO CLAIM IT DID: "when a subject leaves scope every
    --              part goes absent, so every joint goes absent, jLost flips,
    --              and the frame on return is forced full". MEASURED WRONG
    --              (verify_joint_survival.py arm A, 2026-08-18). An
    --              out-of-scope entity emits NO FRAME AT ALL, so this function
    --              never runs, never evaluates `live`, and never observes the
    --              absence it was supposed to infer: `jLost` stayed false
    --              across a 30-frame cull gap and the return frame marked both
    --              joints `unchanged`. The gap is handled where a gap is
    --              actually known — `Tracker:_setScope`, beside `partLost`,
    --              tagged [2.5.0/JGAP]. Read that block, not this one. ***
    --
    -- A joint with an endpoint at slot -1 (a Motor6D reaching outside the
    -- tracked set) is PERMANENTLY ABSENT rather than dropped: dropping it
    -- would renumber the joints after it. MEASURED on the first live /4
    -- recording: zero joints in that file have a -1 endpoint, so this is a
    -- correctness path, not a common one.
    local jn, jPresent, jChanged, jPoses, jFlat, jnf, jAnyAbsent = 0, nil, nil, nil, nil, 0, false
    if self.captureJoints then
        local jl = entry.rig.joints or {}
        jn = #jl
        jPresent, jChanged, jPoses, jFlat = {}, {}, {}, {}
        entry.jEmitted = entry.jEmitted or {}
        entry.jLast    = entry.jLast or {}
        entry.jLost    = entry.jLost or {}
        local insts = entry.jointInsts or {}
        for i = 1, jn do
            local j  = jl[i]
            local mi = insts[i]
            local s0 = (j.part0Slot or -1) + 1     -- #J is 0-based, present is 1-based
            local s1 = (j.part1Slot or -1) + 1
            local live = mi ~= nil and mi.Parent ~= nil
                     and s0 >= 1 and s1 >= 1
                     and present[s0] == true and present[s1] == true
            if not live then
                jAnyAbsent = true
                jPresent[i] = false
                jChanged[i] = false
            else
                local s = encode(mi.Transform)
                jPresent[i] = true
                jChanged[i] = (not entry.jEmitted[i])
                           or (entry.jLost[i] ~= false)
                           or (s ~= entry.jLast[i])
                entry.jLast[i]    = s
                entry.jEmitted[i] = true
                jPoses[i] = s
                jnf += 1; jFlat[jnf] = s
                -- LOUDNESS, and it is the whole reason this counter exists.
                -- Motor6D.Transform is written by the Animator; if it reads
                -- back as identity on a live client this feature records
                -- 15 columns of nothing per rig per frame and NOTHING else in
                -- the file would say so. The `#H` record carries both totals
                -- so the FIRST live recording answers the question out loud.
                self.jointCols = (self.jointCols or 0) + 1
                if s ~= self.identityPose then
                    self.jointMoved = (self.jointMoved or 0) + 1
                end
            end
            if (not live) ~= entry.jLost[i] then entry.jLost[i] = not live end
        end
    end

    return {
        uid = entry.uid, rev = entry.rev or 0, n = n,
        present = present, changed = changed, poses = poses,
        -- [2.5.0/JOINTS] nil on a /4 file, so every downstream `if e.jn` is a
        -- single nil test and the /4 path is byte-identical.
        jn = (jn > 0) and jn or nil,
        jPresent = jPresent, jChanged = jChanged, jPoses = jPoses,
        -- Pre-rendered, UNELIDED form: presence bitmap only, every present
        -- slot spelled out. This is what the IR ring buffer stores and what a
        -- session writes when ELIDE_UNCHANGED is off.
        full = tostring(entry.uid) .. "~" .. tostring(entry.rev or 0) .. "~"
             .. (anyAbsent and packBits(present, n) or "") .. "~:"
             .. table.concat(flat, "|", 1, nf)
             .. ((jn > 0)
                 and ("^" .. (jAnyAbsent and packBits(jPresent, jn) or "") .. "~:"
                      .. table.concat(jFlat, "|", 1, jnf))
                 or ""),
    }
end

function Tracker:snapshot(cfg, encode, debugLog)
    -- [2.5.0/JOINTS] Read once per tick, from the SAME cfg the frame is built
    -- under, so a mid-recording toggle cannot make one entity in a frame carry
    -- joints and another not. `identityPose` is re-encoded here rather than
    -- cached at module scope because POS_PRECISION / ROT_PRECISION are live
    -- settings and a cached string would silently stop matching after a
    -- precision change — which would make the `#H` "joints are all identity"
    -- alarm read 100% moved and say nothing.
    self.captureJoints = (cfg.CAPTURE_JOINTS == true)
    self.identityPose  = encode(CFrame.new())
    local entries = {}
    local cameraPos
    local cam = workspace.CurrentCamera
    if cam then cameraPos = cam.CFrame.Position end
    local maxDistSq = cfg.MAX_DISTANCE > 0 and (cfg.MAX_DISTANCE * cfg.MAX_DISTANCE) or nil
    local localPlayer = Players.LocalPlayer
    local now = os.clock()

    -- [2.3.0/RADIUS] + [2.4.0/SCANRADIUS]  THE CAPTURE ORIGIN.
    -- Camera, falling back to the local character's root. Through 2.3.2 this
    -- was written out inline HERE and nowhere else, and the discovery side had
    -- no origin at all — the two halves of the radius rule could not agree
    -- because only one of them had an opinion. It is now `_captureOrigin()`,
    -- one definition, called by both, so a change to the reference point
    -- cannot land on one side only. When neither is readable the origin is nil
    -- and _radiusVerdict HOLDS every verdict rather than inventing one.
    local origin, originMode = _captureOrigin()
    self.originMode = originMode

    for _, p in ipairs((cfg.SRC_PLAYER_PARTS ~= false)
                       and Players:GetPlayers() or {}) do
        -- Per-player include/exclude filter (+ INCLUDE_LOCAL). Excluded
        -- players are skipped entirely: not ensured (so their assets never
        -- enqueue) and not emitted as frame columns (so they stop appearing
        -- in the recording from this tick on, like a player who left).
        -- Re-including them resumes both. Checked live so it works
        -- mid-recording / mid-IR.
        if _shouldRecordPlayer(p, cfg) then
            local entry = self:ensure(p, encode, debugLog)
            if entry then
                local char = p.Character
                local hasChar = char ~= nil
                if hasChar ~= entry.hadChar then
                    if debugLog then
                        debugLog(fmt("uid=%d character %s", p.UserId,
                            hasChar and "REGAINED" or "LOST"))
                    end
                    entry.hadChar = hasChar
                end

                -- respawn / avatar swap: Character identity changed -> rebuild refs
                if hasChar and char ~= entry.char then
                    self:_rebuildRefs(entry, p, encode, debugLog)
                end
                -- mid-recording equip & late mesh streaming & skin/rig swaps:
                -- throttled (~1/s) append-scan + asset rescan + clothing
                -- rescan. _rescanExistingAssets catches parts whose asset id
                -- arrived late OR changed value (skin swap). _rescanClothing
                -- catches mid-game clothing swaps. When _appendNewParts finds
                -- genuinely new parts (the game inserting skin/tool meshes at
                -- round start), we reopen the rescan settle window so changed
                -- content on existing parts is re-checked alongside.
                if hasChar and now - entry.lastScanClock >= 1.0 then
                    entry.lastScanClock = now
                    local added = self:_appendNewParts(entry, char, encode, debugLog)
                    if added and added > 0 then
                        entry.rescanSettled = false
                        entry.consecutiveEmptyRescans = 0
                    end
                    -- [2.4.3/JOINTRETRY] `_appendNewParts` only re-collects
                    -- joints when it APPENDED something; a respawn captures
                    -- every part at once, so `added` is 0 and an empty joint
                    -- graph was never revisited. This is the other half.
                    self:_retryJoints(entry, char, debugLog)
                    self:_rescanExistingAssets(entry, debugLog)
                    self:_rescanClothing(entry, char, debugLog)
                end

                local inRange = true
                if maxDistSq and cameraPos and char then
                    local root = char:FindFirstChild("HumanoidRootPart")
                    if root then
                        local d = root.Position - cameraPos
                        if (d.X*d.X + d.Y*d.Y + d.Z*d.Z) > maxDistSq then inRange = false end
                    end
                end
                if inRange ~= entry.rangeIn and debugLog then
                    debugLog(fmt("uid=%d %s distance range", p.UserId,
                        inRange and "ENTERED" or "EXITED"))
                    entry.rangeIn = inRange
                end

                if inRange then
                    local er = self:_entityRecord(entry, encode, debugLog)
                    if er then
                        entries[#entries+1] = er
                        entry.ticks += 1
                        entry.lastSeenClock = now  -- for per-session rig filtering
                    end
                else
                    entry.culledTicks += 1
                end
            end
        end
    end

    -- POV viewmodel — emit a row in the same frame for the local player's
    -- first-person rig (gun + hands) if a candidate Model is currently
    -- attached. Same data shape as a player row (`uid:cframe|cframe|...`)
    -- with VIEWMODEL_UID as the key. Other tracker plumbing (life splits,
    -- rigData → rig.json revisions) is shared with players.
    if cfg.CAPTURE_VIEWMODEL ~= false then
        self._vmRejectedPaths = self._vmRejectedPaths or {}
        local entry = self.tracked[VIEWMODEL_UID]
        -- Self-heal: if the prior viewmodel is gone (Model destroyed or its
        -- char field no longer matches anything we'd accept), forget it so
        -- we don't keep a row alive pointing at a dead Instance, and so the
        -- diagnostic dump fires when there's truly nothing left.
        if entry and (not entry.char or not entry.char.Parent) then
            -- 2.2.0: retire, do not delete. A bare delete threw away the
            -- revision counter AND any queued `#C`, so the next detection
            -- reopened the SAME (uid, rev) with a different slot table.
            self:_retireEntry(VIEWMODEL_UID, self.currentT,
                "previous Model gone", debugLog)
            entry = nil
            if debugLog then
                debugLog("viewmodel detached (previous Model gone)")
            end
        end

        -- Rebuild detection (weapon swap). When every part captured for the
        -- current life has been destroyed, the game tore the rig down to
        -- build a new one — re-capture as a fresh life so each weapon draw is
        -- its own bounded rig instead of accumulating into one giant entry.
        -- Guarded by a minimum life age so a 1-tick all-dead blink between
        -- teardown and rebuild doesn't spawn a micro-life.
        if entry and entry.char and entry.char.Parent and entry.vmCoreRefs then
            local core = #entry.vmCoreRefs
            local alive = 0
            for _, inst in ipairs(entry.vmCoreRefs) do
                if inst and inst.Parent then alive = alive + 1 end
            end
            -- "Nearly all gone" rather than strictly zero, so one straggler /
            -- shared part surviving the teardown still counts as a rebuild.
            local deadEnough = alive <= math.max(0, math.floor(core * 0.1))
            local lifeAge = (self.currentT or 0) - (entry.lifeFromT or 0)
            if core > 0 and deadEnough and lifeAge > 0.2 then
                self:_viewmodelNewLife(entry, encode, debugLog)
            end
        end

        -- Find a viewmodel candidate, but ONLY when we don't already have
        -- a live entry. _findViewmodel walks every scan-location descendant
        -- and runs the verdict heuristic on every Model it finds
        -- (each verdict calls inst:GetDescendants() to count BaseParts /
        -- Motor6Ds / MeshParts and check the player-body overlap set).
        -- Once locked onto Workspace.ViewModels (Rivals' live FPS rig — 30+
        -- parts, deeply nested), the per-tick cost was ~0.2 s per call,
        -- producing 5 heartbeat stalls per second for the rest of the
        -- recording (192 stalls in 46 s). Caching entry.char and reusing it
        -- until self-heal drops it eliminates the cost entirely. Side
        -- benefit: stops the swap-flap where the verdict's part-count
        -- threshold flips us back and forth between a parent Model
        -- (Workspace.ViewModels) and its child (Workspace.ViewModels.
        -- FirstPerson) every few seconds, producing a messy 6-life rig.
        -- Animating the parent IS animating the child (same descendants),
        -- so locking on the first match loses nothing.
        local vmodel
        if entry then
            vmodel = entry.char
        else
            vmodel = _findViewmodel(self._vmRejectedPaths)
        end

        if vmodel then
            entry = self:ensureViewmodel(vmodel, encode, debugLog) or entry
        elseif debugLog then
            -- No viewmodel currently active. Run the one-shot diagnostic so
            -- we know what Models we considered. Gated per-Tracker (once
            -- per loader execute). Runs even when a stale entry exists.
            _viewmodelDiagnostic(debugLog, self._vmDiagGate)
        end
        if entry and entry.char == vmodel then
            -- Mid-recording equip / late streaming: same throttled scan we
            -- run for players. Real FPS viewmodels almost always swap parts
            -- after first detection — a gun gets welded into the LeftItem /
            -- RightItem placeholders when the player equips, or the engine
            -- streams in MeshId / TextureID after the initial structure
            -- appears. Previously we captured the part list ONCE in
            -- ensureViewmodel and never looked again, so equipped weapons
            -- never made it into the rig. Reuses _appendNewParts (new
            -- BaseParts) and _rescanExistingAssets (late mesh / texture
            -- streaming on existing refs) exactly like the player branch.
            if now - (entry.lastScanClock or 0) >= 1.0 then
                entry.lastScanClock = now
                local added = self:_appendNewParts(entry, vmodel, encode, debugLog)
                if added and added > 0 then
                    entry.rescanSettled = false
                    entry.consecutiveEmptyRescans = 0
                end
                -- [2.4.3/JOINTRETRY] Same hole on the viewmodel: a weapon
                -- draw builds a new life whose Motor6Ds are welded in after
                -- the Model appears, and nothing re-collected them either.
                self:_retryJoints(entry, vmodel, debugLog)
                self:_rescanExistingAssets(entry, debugLog)
            end
            -- only emit when the viewmodel currently exists (Camera child
            -- present); when the viewmodel is detached we just skip the row
            -- for this frame — keeps it absent from any post-detach scenes.
            -- Presence spans: a swapped-away gun's parts go absent here and
            -- their span closes, so the importer hides them instead of
            -- leaving the old gun floating at its last pose. Under /4 the
            -- absence is also carried in the frame's presence bitmap, so it
            -- survives even when the .rig.json does not (crash).
            local er = self:_entityRecord(entry, encode, debugLog)
            if er then
                entries[#entries+1] = er
                entry.ticks += 1
                entry.lastSeenClock = now
            end

            -- Static-template detection. We keep tripping on Rivals'
            -- `PlayerScripts.Assets.Misc.ViewModelRoot` — an anchored
            -- storage rig sitting at a fixed map coordinate
            -- (173.835, 17.000, -48.753 in the Jun-01 test). The actual
            -- rendered viewmodel is wherever Rivals' render-step script
            -- clones / drives the real one. CFrame sampling on the storage
            -- rig produces 879 identical frames, so the import looks like
            -- a static mannequin and the gun (which lives in the *real*
            -- viewmodel, not the template) never makes it in.
            --
            -- Sample the root's position at first emit; after ~2 s of
            -- ticks, if it hasn't budged by 0.001 stud, the verdict is
            -- "this is a template" — add it to the rejected list, drop
            -- the entry, and force the diagnostic dump so the user sees
            -- the next candidate. The rejection survives the rest of the
            -- session (per Tracker), so _findViewmodel walks past it
            -- next tick and either finds something real or returns nil
            -- (in which case the diagnostic dump shows what else exists).
            if not entry._motionVerdict then
                local rootRef = entry.refs[1]
                local rootInst = rootRef and rootRef.inst
                if rootInst and rootInst:IsA("BasePart") then
                    local p = rootInst.Position
                    if not entry._motionBaselinePos then
                        entry._motionBaselinePos = p
                        entry._motionBaselineTick = entry.ticks
                    elseif entry.ticks - entry._motionBaselineTick >= 60 then
                        -- ~2 s @ 30 Hz. Tick rate could differ; if a user
                        -- runs at 10 Hz it's a longer real-time window
                        -- (still fine — anchored templates never move at
                        -- all, the verdict is unambiguous).
                        local moved = (p - entry._motionBaselinePos).Magnitude > 0.001
                        if moved then
                            entry._motionVerdict = "moving"
                        else
                            entry._motionVerdict = "static"
                            local path = (entry.rig and entry.rig.sourcePath) or "?"
                            if debugLog then
                                debugLog(fmt("viewmodel at %s appears STATIC "
                                    .. "after %d ticks (root frozen at "
                                    .. "%.3f,%.3f,%.3f) — likely storage "
                                    .. "template, NOT the rendered FPS rig. "
                                    .. "Adding to rejection list and re-scanning.",
                                    path, entry.ticks - entry._motionBaselineTick,
                                    p.X, p.Y, p.Z))
                            end
                            self._vmRejectedPaths[path] = true
                            -- 2.2.0 — THIS LINE PRODUCED D-A AND D-B.
                            -- It used to be `self.tracked[VIEWMODEL_UID] = nil`.
                            -- MEASURED on the first live /4 recording: it fired
                            -- at t=2.062 against Rivals' storage template, the
                            -- 8-slot entry vanished with its rev counter, and
                            -- 66 ms later `Workspace.ViewModels.FirstPerson`
                            -- was captured as a fresh 27-slot entry at rev 0
                            -- again. The `#P` that followed re-declared slots
                            -- 0..7 with different part names and extended the
                            -- table to 27, and the frame at t=2.0967 marked all
                            -- 27 unchanged with zero poses. 1567 of 1628 frames
                            -- became undecodable. The rejection itself is
                            -- correct and stays; what was wrong was dropping
                            -- the entity without closing its revision.
                            self:_retireEntry(VIEWMODEL_UID, self.currentT,
                                "static-template rejection: " .. path, debugLog)
                            -- Force the diagnostic dump on the next tick
                            -- when no viewmodel is found, so the user sees
                            -- what other candidates exist.
                            self._vmDiagGate = { done = false }
                        end
                    end
                end
            end
        end
    end

    -- ----------------------------------------------------------------
    -- [2.3.0/DISCOVER] + [2.3.0/RADIUS]  Discovered subjects.
    --
    -- Ordered AFTER players and the viewmodel deliberately: a player is never
    -- radius-culled, so putting players first means the frame's leading
    -- columns are the ones that are always there, and a truncated file still
    -- carries the entities the replay is about.
    -- ----------------------------------------------------------------
    if cfg.SRC_SUBJECTS ~= false then
        self:applyDiscovery(cfg, encode, debugLog)
        for _, entry in pairs(self.tracked) do
            if entry.isSubject then
                local live = self:_liveAnchor(entry)
                if not live then
                    -- The anchor part was streamed out or destroyed. Leave
                    -- scope with the reason stated; applyDiscovery decides
                    -- whether the whole subject is gone.
                    if entry.inScope then
                        self:_setScope(entry, false, nil, "gone", debugLog)
                    end
                elseif self:_radiusVerdict(entry, origin, cfg, debugLog) then
                    self:_seatWatch(entry, debugLog)
                    local er = self:_entityRecord(entry, encode, debugLog)
                    if er then
                        entries[#entries + 1] = er
                        entry.ticks += 1
                        entry.lastSeenClock = now
                    end
                else
                    entry.culledTicks += 1
                end
            end
        end
    end

    return entries
end

-- ----------------------------------------------------------------------------
-- [2.5.2/ROSTER]  READ-ONLY INTROSPECTION OF THE CAPTURE LAYER.
--
-- WHY THIS LIVES ON THE TRACKER AND NOT IN THE UI. The Record tab reported
-- "Players tracked" from the era when players were the only source. Since
-- 2.2.0 there are players, discovered rigs, vehicles, skinned meshes, moving
-- assemblies, a viewmodel and a camera, and the panel said nothing about any
-- of them. Rebuilding that panel out of `cfg` would produce a panel that
-- reports what was ASKED FOR. What is needed is what is being WRITTEN, and the
-- two disagree exactly when something is wrong -- which is the only time
-- anybody looks at a debug panel.
--
-- So every field below is read from state the EMIT PATH itself writes:
--
--   `emitting` <- `entry.lastSeenClock`. `Tracker:snapshot` stamps it at its
--                 three emit sites and nowhere else (players, viewmodel,
--                 subjects), immediately after `_entityRecord` returned a row.
--                 A source whose toggle is ON but whose rows are not reaching
--                 the frame therefore reads NOT emitting, which is the whole
--                 point. `culledTicks` is its counterpart and is reported
--                 BESIDE it, never instead of it.
--   `dist`     <- `entry.lastDist` for a subject: the exact magnitude
--                 `_radiusVerdict` compared against R and R*H on its last
--                 pass. NOT recomputed -- a second measurement is free to
--                 disagree with the rule, and a panel that can disagree with
--                 the rule is worse than no panel. Players and the viewmodel
--                 have no `lastDist` because they are never radius-culled, so
--                 for them (and only them) a live distance is measured here
--                 and flagged `distLive` so the reader knows which it is.
--   `scope`    <- `entry.inScope`. Players and the viewmodel report "always",
--                 not a state they do not have: `_radiusVerdict` returns true
--                 for `not entry.isSubject` before it reads anything.
--   `slots`    <- `#entry.refs`, the slot-table width the stream declares.
--
-- COST. One pass over `self.tracked`, table reads only, plus at most one
-- `.Position` read per PLAYER row. It deliberately does not walk `entry.refs`
-- to count live parts: ~800 `.Parent` reads at the panel's refresh rate is the
-- same shape of cost that made discovery a quarter-second stall, and the panel
-- whose job is to display that stall must not add one.
-- Fields of `Tracker`, not chunk-level locals: this file already declares
-- 205 locals at chunk scope and Luau's per-function local budget is finite.
-- Nothing here needs module scope, so nothing here takes any.
Tracker.ROSTER_ORDER = {
    player = 1, viewmodel = 2, rig = 3, vehicle = 4, skinned = 5, assembly = 6,
}

-- [2.5.3/ONEROSTER]  THE READ-ONLY ANCHOR IS NOT A SECOND FUNCTION.
--
-- 2.5.2 had TWO: `Tracker:_liveAnchor(entry, noWrite)` -- the rule, with a flag
-- -- and a `Tracker._rosterAnchor` twin written independently minutes later.
-- Both returned the same Instance by the same selection order, and a verifier
-- arm proved they did, which is the strongest possible statement that one of
-- them was surplus. The twin is gone; every reader passes `noWrite`.
--
-- It took one hardening with it, on purpose. The twin wrapped
-- `entry.seed:IsA("BasePart")` in a pcall the rule does not have, so the
-- READOUT survived a seed the RECORDER crashes on -- a panel that keeps
-- drawing through the failure it exists to report. If that pcall is wanted it
-- belongs on `_liveAnchor`, where the recorder gets it too.

-- The discovery counters, in ONE place, so the screen and the file cannot
-- disagree about them. Every expression here was lifted verbatim out of
-- `Session:writeHealth`, which now calls this instead of building its own
-- table -- the `#H` record's `discovery` object is by construction the same
-- object the Record tab draws. That matters more than it sounds: `lastScanMs`
-- was 252 ms every 3 s for months, it was in every `#H`, and nothing on screen
-- ever showed it.
--
-- Panel-only liveness (`scanBusy`, `scanFailed`) is deliberately NOT added
-- here. It would change what `#H` contains, and the point of this refactor is
-- that `#H` does not change. `Tracker:rosterSnapshot` carries it instead.
function Tracker:healthCounters()
    -- [2.5.2/SCANCOST] one rounding rule for the cost fields. `v and ... or nil`
    -- is safe for 0 here because 0 is TRUE in Lua, so a phase that measured
    -- exactly zero is reported as 0 and not dropped as absent -- the two mean
    -- very different things and this file has been bitten by the difference.
    local function _ms2(v)
        return v and (math.floor(v * 100 + 0.5) / 100) or nil
    end
    return {
        scans       = self.scanCount,
        lastScanMs  = self.scanMs and (math.floor(self.scanMs * 100 + 0.5) / 100) or nil,
        subjects    = self.subjectsSeen,
        cappedTicks = self.subjectsCapped,
        originBlind = self.originUnreadableTicks,
        rigsUnresolved = self.scanStats and self.scanStats.rigsUnresolved or nil,
        oversize    = self.scanStats and self.scanStats.oversize or nil,
        originMode  = self.originMode or (self.scanStats and self.scanStats.originMode)
                      or nil,
        outOfRadius = self.scanStats and self.scanStats.outOfRadius or nil,
        anchorsFound = self.scanStats and self.scanStats.anchorsFound or nil,
        candidates  = self.scanStats and self.scanStats.candidates or nil,
        nearestRejectedStuds = self.scanStats
                               and self.scanStats.nearestRejectedStuds or nil,
        deferred    = self.subjectsDeferred,
        cappedNearestStuds = self.rankStats and self.rankStats.cappedNearestStuds
                             or nil,
        admittedFarthestStuds = self.rankStats
                                and self.rankStats.admittedFarthestStuds or nil,
        -- [2.5.2/SCANCOST]  WHAT `lastScanMs` IS AND IS NOT.
        --
        -- `lastScanMs` above is WALL CLOCK across the scan coroutine, and that
        -- coroutine spends most of it inside `task.wait()` on purpose. Read on
        -- its own it says "the client froze for that long", which is FALSE and
        -- was believed for a round. `scanCpuMs` is the only term that can
        -- stall a frame; `scanYieldMs` + `scanYields` are the politeness, and
        -- `scanYields x (1 / client fps)` reconstructs the difference.
        -- `instances` is the divisor for every per-instance cost anyone will
        -- ever want to derive from this, and its absence is why the first
        -- attempt had to be reconstructed by regression against frame period.
        instances   = self.scanStats and self.scanStats.instances or nil,
        scanCpuMs   = _ms2(self.scanStats and self.scanStats.cpuMs),
        scanYieldMs = _ms2(self.scanStats and self.scanStats.msYield),
        scanYields  = self.scanStats and self.scanStats.yields or nil,
        -- The phase split. GetDescendants is the unchunkable one.
        msGetDesc   = _ms2(self.scanStats and self.scanStats.msGetDesc),
        msClassify  = _ms2(self.scanStats and self.scanStats.msClassify),
        msAssembly  = _ms2(self.scanStats and self.scanStats.msAssembly),
        msAnchors   = _ms2(self.scanStats and self.scanStats.msAnchors),
        msSort      = _ms2(self.scanStats and self.scanStats.msSort),
        msPlayerSet = _ms2(self.scanStats and self.scanStats.msPlayerSet),
    }
end

-- One row per tracked entity, grouped and ordered by source, plus the counters
-- and the source-toggle states a reader needs to tell "nothing found" from
-- "source is off". Returns a plain table; it touches nothing.
function Tracker:rosterSnapshot(cfg)
    cfg = cfg or {}
    local now = os.clock()
    -- FRESHNESS WINDOW for `emitting`. Three tick intervals, floored at 0.5 s.
    -- One interval would flicker against the panel's own 0.2 s repaint and
    -- against a recorder running behind its requested rate -- which is exactly
    -- the state this panel exists to make visible, so the readout must not
    -- itself become noise in it.
    local rate = tonumber(cfg.TICK_RATE) or 30
    if rate < 1 then rate = 1 end
    local fresh = math.max(0.5, 3.0 / rate)

    local origin, originMode = _captureOrigin()
    local R = math.max(1, cfg.CAPTURE_RADIUS or 300)
    local H = math.max(1.0, cfg.RADIUS_HYSTERESIS or 1.2)

    local rows, counts = {}, {}
    local total, emitting = 0, 0
    for uid, e in pairs(self.tracked) do
        local source
        if uid == VIEWMODEL_UID then
            source = "viewmodel"
        elseif e.isSubject then
            source = tostring(e.subjectKind or "subject")
        else
            source = "player"
        end

        -- Resolved ONCE per row: it is the only property-touching call in this
        -- function and doing it twice would double the panel's whole cost.
        -- `true` is `noWrite` -- see [2.5.3/ONEROSTER] above.
        local anchor = self:_liveAnchor(e, true)

        local dist, distLive = nil, false
        if e.isSubject then
            dist = e.lastDist
        elseif origin ~= nil and anchor ~= nil then
            local p = _anchorPos(anchor)
            if p then
                dist = (p - origin).Magnitude
                distLive = true
            end
        end

        local isEmitting = (e.lastSeenClock ~= nil)
                           and ((now - e.lastSeenClock) <= fresh)
        total = total + 1
        if isEmitting then emitting = emitting + 1 end
        counts[source] = (counts[source] or 0) + 1

        -- [2.5.3/ONEROSTER] Slots whose part is not lost, by `_entityRecord`'s
        -- OWN predicate (`partLost[i] ~= true`) rather than a second definition
        -- of presence. Table reads only -- no `.Parent`, no `.Position` -- so
        -- it does not put the panel back on the per-part cost curve the
        -- discovery stall taught this project to stay off.
        local refs, lost = e.refs or {}, e.partLost or {}
        local present = 0
        for i = 1, #refs do
            if lost[i] ~= true then present = present + 1 end
        end

        rows[#rows + 1] = {
            uid    = uid,
            name   = e.displayName or ("uid " .. tostring(uid)),
            source = source,
            slots  = #refs,
            present = present,
            -- [2.5.3/ONEROSTER] the in-world overlay's fields, off the SAME
            -- row the panel draws. `exempt` is the same fact as
            -- `scope == "always"`, kept under the overlay's name because the
            -- overlay's question is "does a band verdict apply to this?" and
            -- the panel's is "what state is it in?".
            exempt = not e.isSubject,
            inScope = e.inScope ~= false,
            anchor = anchor,
            joints = (e.rig and e.rig.joints) and #e.rig.joints or 0,
            seats  = e.seats and #e.seats or 0,
            rev    = e.rev,
            dist   = dist,
            distLive = distLive,
            -- "always" is not a synonym for "in". A player is not in scope;
            -- a player is not SUBJECT to scope, and a panel that printed "in"
            -- would be inviting the reader to believe a rule ran.
            scope  = e.isSubject and ((e.inScope ~= false) and "in" or "out")
                     or "always",
            emitting = isEmitting,
            ticks  = e.ticks or 0,
            culled = e.culledTicks or 0,
            live   = anchor ~= nil,
        }
        -- `band` from the ONE definition `_radiusVerdict` is built on, and
        -- only where a distance exists. nil otherwise: `Tracker.rowState`
        -- reads nil as "unknown" and says so instead of guessing.
        local rr = rows[#rows]
        rr.band = rr.dist and (Tracker.radiusBand(rr.dist, cfg)) or nil
    end

    table.sort(rows, function(x, y)
        local ox = Tracker.ROSTER_ORDER[x.source] or 9
        local oy = Tracker.ROSTER_ORDER[y.source] or 9
        if ox ~= oy then return ox < oy end
        local dx = x.dist or math.huge
        local dy = y.dist or math.huge
        if dx ~= dy then return dx < dy end
        return x.uid < y.uid
    end)

    -- The camera is NOT a tracker entry -- the tick loop appends its own
    -- `{cam=...}` column after `Tracker:snapshot` returns -- so it is reported
    -- as its own thing rather than faked into a row. `readable` mirrors the
    -- condition `captureCameraStr` actually fails on.
    local camOk = false
    do
        local okc, c = pcall(function() return workspace.CurrentCamera end)
        camOk = okc and c ~= nil
    end
    -- [2.5.3/CAMTICK] MEASURED, through the same freshness window every row
    -- uses. This was the one field on this panel that was not derived from
    -- the emit path, and it is not any more.
    local camEmitting = (self.camLastClock ~= nil)
                        and ((now - self.camLastClock) <= fresh)

    return {
        rows = rows, counts = counts, total = total, emitting = emitting,
        health = self:healthCounters(),
        scanBusy = self.scanBusy and true or false,
        scanFailed = (self.scanStats and self.scanStats.scanFailed) and true or false,
        originMode = originMode, originReadable = origin ~= nil,
        radius = R, leaveRadius = R * H,
        freshWindow = fresh,
        -- Mirrors the exact guards in `Tracker:snapshot` and the tick loop, so
        -- "0 vehicles" can be read as "none in range" and not confused with
        -- "world subjects are switched off".
        sources = {
            players   = (cfg.SRC_PLAYER_PARTS ~= false),
            viewmodel = (cfg.CAPTURE_VIEWMODEL ~= false),
            subjects  = (cfg.SRC_SUBJECTS ~= false),
            camera    = cfg.SRC_CAMERA and true or false,
        },
        cameraReadable = camOk,
        cameraEmitting = camEmitting,
        cameraTicks = self.camTicks or 0,
    }
end

-- Build the rig payload. `sinceClock` (optional) excludes players not seen
-- since that clock time — the tracker persists across recordings (for Instant
-- Replay), so without this filter a recording's rig would include stale players
-- from earlier sessions who have NO frames in this .rec (they import as a
-- frozen pile of boxes at the origin).
-- ROCORDER-RIG/4: each player gets a `revisions[]` array. A revision is one
-- "life" — a closed [fromT, toT] window with its own rig (parts/joints/
-- clothing/charMeshes). The current life is recorded with `toT = nil` (still
-- active at end of recording). The importer reads revisions and builds ONE
-- armature per life in its own sub-collection, with visibility keyframed.
-- 2.0.0: every revision now carries its own `rev` id — the SAME id the frame
-- stream tags its columns with, so a consumer never has to infer which
-- revision a frame belongs to from a [fromT, toT] window on a clock that used
-- to disagree with the frames (G15). `fromT`/`toT` are clamped at 0 because
-- the Tracker survives across recordings. Joints carry part0Slot/part1Slot,
-- and bindPose gets a slot-keyed projection in `bindPoseSlots`.
-- Backward-compat note for the importer: a player record may have either
-- `revisions = [...]` (RIG/3) or the old `{rigType, parts, joints, ...}`
-- top-level fields (RIG/2), depending on which recorder produced it.
-- `bindPose` is captured off a posed CLONE of the character, so its keys are
-- raw Instance names — the one join in this file that CANNOT be made
-- slot-keyed at capture time, because the clone's Instances are not the
-- tracked Instances. We project it onto slots here so consumers never have to
-- do the name join themselves, and we count the misses instead of pretending
-- there are none. Falls back to the de-duplicated "<name>_2" form.
local function _bindPoseBySlot(rev)
    local bp = rev.bindPose
    local parts = rev.parts
    if not bp or not parts then return nil, 0 end
    local out, missed = nil, 0
    for i, p in ipairs(parts) do
        local nm = p.name
        local cf = nm and (bp[nm] or bp[(tostring(nm):gsub("_%d+$", ""))])
        if cf then
            out = out or {}
            out[tostring(i - 1)] = cf
        else
            missed += 1
        end
    end
    return out, missed
end

function Tracker:rigData(filenameForRef, sinceClock)
    -- Give in-flight engine-garment captures a bounded window to finish so
    -- their deformedGeom pointers land in this rig data. (Measured race: a
    -- 4.8 s recording saved rig.json at :20 while the wrapped mesh completed
    -- at :21 — the import then silently ran the old reconstruction fallback.)
    do
        local deadline = os.clock() + 8
        while (_G.ROCORDER_DEFORM_PENDING or 0) > 0 and os.clock() < deadline do
            task.wait(0.1)
        end
    end
    local data = {
        format = RIG_FORMAT,
        recFile = filenameForRef,
        capturedAt = os.time(),
        players = {},
    }
    local n = 0
    for uid, e in pairs(self.tracked) do
        if (not sinceClock) or (e.lastSeenClock and e.lastSeenClock >= sinceClock) then
            local revisions = {}
            -- Revisions from entries that were RETIRED earlier in this session
            -- come first: their revision ids are lower by construction (the
            -- ledger is monotonic) and the stream declared them, so the
            -- sidecar has to as well.
            for _, life in ipairs((self.retired[uid] or {}).lives or {}) do
                revisions[#revisions + 1] = life
            end
            for _, life in ipairs(e.lifeHistory or {}) do
                revisions[#revisions + 1] = life
            end
            -- Current still-active life snapshotted now. toT=nil means
            -- "still alive at recording end" — importer treats it as
            -- ending at the last frame.
            revisions[#revisions + 1] = {
                rev             = e.rev or 0,
                fromT           = e.lifeFromT or 0,
                toT             = nil,
                rigType         = e.rig.rigType,
                parts           = e.rig.parts,
                partSpans       = self:_spansSnapshot(e, nil),
                joints          = e.rig.joints,
                clothing        = e.rig.clothing,
                characterMeshes = e.rig.characterMeshes,
                externalParts   = e.rig.externalParts,
                bindPose        = e.rig.bindPose,
            }
            -- ROCORDER/4: every revision carries its own `rev` id (the id the
            -- frame stream tags its columns with) and a slot-keyed projection
            -- of bindPose. fromT/toT are clamped at 0 because the Tracker
            -- survives across recordings, so a life that began before this
            -- file's Start would otherwise carry a timestamp from a clock this
            -- file knows nothing about.
            for ri, rv in ipairs(revisions) do
                if rv.rev == nil then rv.rev = ri - 1 end
                rv.fromT = math.max(0, rv.fromT or 0)
                if rv.toT ~= nil then rv.toT = math.max(0, rv.toT) end
                local bps, missed = _bindPoseBySlot(rv)
                if bps then
                    rv.bindPoseSlots = bps
                    if missed > 0 then rv.bindPoseSlotsMissed = missed end
                end
            end
            data.players[tostring(uid)] = {
                userId       = e.uid,
                name         = e.rig.name,
                displayName  = e.displayName,
                revisions    = revisions,
                -- 2.3.0. `kind` is additive: RIG/4 consumers that do not know
                -- it read the record exactly as before. It is what lets an
                -- importer put NPCs, vehicles and players in their own
                -- collections instead of guessing from the uid's sign.
                kind         = e.subjectKind
                               or (e.isViewmodel and "viewmodel" or "player"),
                subjectPath  = e.isSubject and e.rig.sourcePath or nil,
                scopeEnters  = e.scopeEnters,
                scopeExits   = e.scopeExits,
            }
            n += 1
        end
    end
    -- Entities that are ONLY retired (nothing live under that uid at Stop).
    -- The viewmodel reaches this state whenever the last thing that happened
    -- to it was a self-heal or a static-template rejection.
    for uid, keep in pairs(self.retired) do
        if data.players[tostring(uid)] == nil and #(keep.lives or {}) > 0
           and ((not sinceClock)
                or (keep.lastSeenClock and keep.lastSeenClock >= sinceClock)) then
            local revisions = {}
            for _, life in ipairs(keep.lives) do
                revisions[#revisions + 1] = life
            end
            for ri, rv in ipairs(revisions) do
                if rv.rev == nil then rv.rev = ri - 1 end
                rv.fromT = math.max(0, rv.fromT or 0)
                if rv.toT ~= nil then rv.toT = math.max(0, rv.toT) end
                local bps, missed = _bindPoseBySlot(rv)
                if bps then
                    rv.bindPoseSlots = bps
                    if missed > 0 then rv.bindPoseSlotsMissed = missed end
                end
            end
            data.players[tostring(uid)] = {
                userId      = uid,
                name        = keep.name,
                displayName = keep.displayName,
                revisions   = revisions,
                kind        = keep.kind or "player",
                retiredOnly = true,
            }
            n += 1
        end
    end
    return data, n
end

----------------------------------------------------------------
-- Session — one on-disk recording (.rec + .rig.json + .debug.log)
----------------------------------------------------------------
local Session = {}; Session.__index = Session

function Session.new(folder, cfg, debugEnabled)
    -- New (1.24.0) layout: each recording gets its own subfolder under
    -- ROCORDER/recordings/, named with a human-readable
    -- <date>_<time>__<game-slug>__session pattern. The `folder` argument
    -- is the workspace root (FOLDER); we ignore it for output paths and
    -- write to the per-recording subfolder we create here. Old recordings
    -- with the flat `replay_<placeId>_<unix>.rec` layout remain readable
    -- via the Files-tab dual-scan in rec:GetRecordings.
    local base = newRecordingBase("session")
    local recFolder = recordingFolderPath(base)
    if not isfolder(RECORDINGS_FOLDER) then pcall(makefolder, RECORDINGS_FOLDER) end
    if not isfolder(recFolder) then pcall(makefolder, recFolder) end
    local self = setmetatable({
        folder        = recFolder,    -- write target = per-recording subfolder
        base          = base,
        filename      = base .. ".rec",
        rigFilename   = base .. ".rig.json",
        debugFilename = base .. ".debug.log",
        metaFilename  = base .. ".meta.json",
        debugEnabled  = debugEnabled,
        buffer        = {},
        debugBuffer   = {},
        tickCount     = 0,       -- FRAMES actually written (= distinct samples)
        slotCount     = 0,       -- tick slots those frames stand for
        padSlots      = 0,       -- slotCount - tickCount: the v3 duplicate count
        gapCount      = 0,
        stallCount    = 0,
        flushFailures = 0,
        recordCount   = 0,
        recordErrors  = 0,
        -- G15 skew: how late each sample was against the slot it was credited
        -- to. v3 never measured this, which is why every recording on disk is
        -- wrong by an unknown amount.
        skewN         = 0,
        skewSum       = 0,
        skewMax       = 0,
        skewHist      = { 0,0,0,0,0,0,0,0,0,0 },
        healthAt      = 0,
        -- ROCORDER/4 elision state, per SESSION (never per tracker) so an
        -- Instant Replay clip and a live recording cannot contaminate each
        -- other's carry-forward.
        entSeen       = {},      -- uid -> revision last written in THIS file
        forceFull     = true,    -- first frame of a file is never elided
        keyAt         = -1e9,    -- t of the last "!" keyframe
        keyCount      = 0,
        startedAt     = os.time(),
        startClock    = os.clock(),
        cfg           = cfg,
        bytesWritten  = 0,
        placeId       = game.PlaceId,
        placeName     = lookupGameName(game.PlaceId),
    }, Session)
    return self
end

-- Skew histogram edges in seconds. The point is the MAGNITUDE of G15, which
-- has never been measured on any recording that exists.
local SKEW_EDGES = { 0.005, 0.010, 0.020, 0.040, 0.080, 0.160, 0.320, 0.640, 1.280 }
function Session:noteSkew(skew)
    if skew < 0 then skew = 0 end
    self.skewN += 1
    self.skewSum += skew
    if skew > self.skewMax then self.skewMax = skew end
    local b = #SKEW_EDGES + 1
    for i, e in ipairs(SKEW_EDGES) do
        if skew < e then b = i; break end
    end
    self.skewHist[b] += 1
end

function Session:_path(name) return self.folder .. "/" .. name end

-- [2.3.0/POLICY]  The capture policy that produced this file.
--
-- A reader must never have to INFER why an entity is in a recording or why it
-- stopped being in one. `capturePolicy` says what the rule WAS; the `#R`
-- records say when it fired. Stamped into the .rec header, the .meta.json and
-- the `#M` end record, so it survives losing any one of them.
--
-- `basis` is not decoration. Every default here was derived from
-- evidence/replay/survey/results (four live games) and the string names the
-- artifact, so the next person to change a default has to argue with a
-- measurement instead of with a preference.
local function _capturePolicy(cfg)
    local kinds = cfg.SUBJECT_KINDS or "Rigs+Vehicles"
    return {
        subjectsEnabled  = cfg.SRC_SUBJECTS ~= false,
        subjectKinds     = kinds,
        radiusStuds      = cfg.CAPTURE_RADIUS,
        hysteresis       = cfg.RADIUS_HYSTERESIS,
        leaveRadiusStuds = (cfg.CAPTURE_RADIUS or 300)
                           * (cfg.RADIUS_HYSTERESIS or 1.2),
        originPreference = "camera, then local HumanoidRootPart",
        playersAlwaysIncluded = true,
        playerMaxDistance = cfg.MAX_DISTANCE,
        maxSubjectParts  = cfg.MAX_SUBJECT_PARTS,
        maxSubjects      = cfg.MAX_SUBJECTS,
        discoverIntervalSec = cfg.DISCOVER_INTERVAL,
        -- [2.5.2/SCANCOST] said once, in the header, because a reader who
        -- meets `discovery.lastScanMs` for the first time in an #H record has
        -- no way to know it is not CPU. It is not. See discovery.scanCpuMs.
        discoveryScanMsMeaning = "#H discovery.lastScanMs is WALL CLOCK across "
            .. "the scan coroutine, which yields task.wait() every 2000 "
            .. "instances -- one whole rendered frame per yield. The frame-"
            .. "stalling part is discovery.scanCpuMs; the difference is "
            .. "discovery.scanYieldMs over discovery.scanYields waits",
        -- [2.4.0/SCANRADIUS] + [2.4.0/NEARFIRST]. Stated because through 2.3.2
        -- this block described a policy the code did not implement: DISCOVERY
        -- had no distance test of any kind and the cap picked in hash order
        -- over Instance pointers (REPLAY_STATUS.md 3.11 — four subjects
        -- tracked at 5,000 studs, none of the four at 50). These three keys
        -- say what 2.4.0 does, and evidence/replay/recorder_v2/
        -- verify_capture_layer.py proves each of them off decoded bytes.
        --
        -- [2.4.4/NOSELFCERT] `discoveryRadiusBounded = true` USED TO BE THE
        -- FOURTH, and it is gone. It was a bare literal — no code path could
        -- ever make it false — so it detected an OLD recorder and never a
        -- REGRESSED one: strip the distance test out of Subjects.scan and the
        -- header still certified that discovery was radius-bounded.
        --
        -- It cannot be honestly derived HERE either. This block is written
        -- into the `#H` at session START, before any scan has run, so the
        -- recorder has nothing to derive from; deriving it from
        -- `cfg.CAPTURE_RADIUS` would only re-detect configuration, which is
        -- not the thing that regressed. Every other key in this table is a
        -- CONFIGURATION fact, which the recorder does know at this moment.
        --
        -- The evidence lives in the artifact instead — but NOT in the place
        -- this comment named until Round 13. RETRACTED: `discovery.outOfRadius`
        -- and `discovery.originMode` are fields of the `stats` table LITERAL in
        -- `Subjects.scan`, built before the loop, so they survive deleting the
        -- distance test and are absent only when no SCAN ran. Keying on them
        -- passed a regressed recorder, MEASURED.
        --
        -- The evidence is the SEPARATION in the values:
        --     farthestKeptStuds <= radiusStuds * hysteresis < nearestRejected
        -- assigned in the ADMITTED and REFUSED branches respectively, the
        -- second reachable only through the comparison itself, plus
        -- `Subjects.rank`'s `admittedFarthestStuds` per `#H` tick as a second
        -- producer. `validate_latest.py` criterion 2 derives the claim from
        -- those and treats a missing key as NO CLAIM rather than as failure;
        -- `recorder_v2/verify_bounded_gate.py` holds the arms, including a file
        -- written by this loop with the distance test actually removed.
        discoveryScanRadiusStuds = (cfg.CAPTURE_RADIUS or 300)
                                   * (cfg.RADIUS_HYSTERESIS or 1.2),
        subjectSelection = "nearest-first by distance from the capture origin; "
            .. "an already-tracked subject keeps its place but still consumes "
            .. "budget; a candidate outside the ENTER radius that is not yet "
            .. "tracked is DEFERRED, not declared",
        declarationRule = "a subject is declared (#E/#P/#J) on the tick it "
            .. "first enters the enter-radius, never before, so a declared "
            .. "entity with zero columns cannot appear unexplained",
        vehicleUnit      = "assembly via BasePart:GetConnectedParts(true) from "
            .. "a stable seed; player-character parts excluded",
        seatedPlayerPolicy = "the player stays its own entity in world space; "
            .. "occupancy is stated in #O and never folded into the vehicle's "
            .. "slot table",
        gapPolicy = "leaving scope closes every presence span and forces a full "
            .. "row on return, so nothing interpolates across the gap",
        -- [2.5.0/JOINTS] Declared true/false, NEVER omitted: a reader that
        -- finds the key absent cannot tell "old file" from "no joints in this
        -- one". That was the reason when this was hardcoded false and it is
        -- still the reason now that it can be either.
        jointPoses  = cfg.CAPTURE_JOINTS == true,
        jointSource = (cfg.CAPTURE_JOINTS == true) and "Motor6D.Transform" or nil,
        jointIndexRule = (cfg.CAPTURE_JOINTS == true)
            and ("a joint column is keyed on its INDEX in this (uid, rev)'s #J "
              .. "`j` array. That index is stable and append-only for the life "
              .. "of the revision: a re-collected joint graph refines an "
              .. "existing entry in place and appends new ones, and a joint "
              .. "that disappears keeps its index and is reported ABSENT. A "
              .. "joint is present only when BOTH its endpoint slots are "
              .. "present in the same frame, so the presence bitmap, the "
              .. "radius rule, the hysteresis and the gap policy carry over "
              .. "with no second mechanism")
            or nil,
        jointPosesNote = (cfg.CAPTURE_JOINTS == true)
            and ("per-joint Motor6D.Transform is written every tick, in the "
              .. "`^` section of each entity token. This makes the file "
              .. "ROCORDER/5 and a /4 reader MUST refuse it.")
            or ("ROCORDER/4 carries no per-joint pose. Joints are in the "
              .. "sidecar (#J) for the bind graph only. Set CAPTURE_JOINTS to "
              .. "write them; see CAPTURE_LAYER.md section 6 for the price."),
        basis = "defaults sized from evidence/replay/survey/results (4 live "
            .. "games, survey v1.2.0); see evidence/replay/CAPTURE_LAYER.md",
    }
end

function Session:writeHeader(roster, scanStats)
    -- [2.5.0/JOINTS] THE VERSION IS A PROPERTY OF THE FILE. With joints off
    -- THE FRAME STREAM is byte-for-byte the /4 every existing consumer reads,
    -- and it still says ROCORDER/4.
    -- THIS SAID "every constitutive record" AND THAT IS MEASURED FALSE: the
    -- header's `capturePolicy` note text differs (nothing keys on it), and
    -- `#J`, which IS constitutive, can declare MORE joints than 2.4.4-alpha
    -- does because `_appendNewParts` calls `_mergeJoints` unconditionally.
    -- See the three-part correction in the [2.5.0/JOINTS] block at the top of
    -- this file; part three is OPEN. With joints on the frame grammar carries a section a /4
    -- reader cannot parse, so it says ROCORDER/5 AND declares `joints/1` in
    -- requiredFeatures — two independent refusals, because the whole reason
    -- this is a bump and not an "additive" annotation is that a frame's joint
    -- poses are constitutive the moment anything consumes them.
    local jointsOn = self.cfg.CAPTURE_JOINTS == true
    -- [2.5.0/FEATHOLE]  BUILT BY APPEND, NEVER BY A CONSTRUCTOR WITH
    -- CONDITIONAL ENTRIES. This was `{ "frame/4", "slots/1", "presence/1",
    -- elide and "unchanged/1" or nil, jointsOn and "joints/1" or nil }`, and
    -- with ELIDE_UNCHANGED off and joints ON the fourth entry is nil while the
    -- fifth is not -- a table with a HOLE. Lua's `#` is then permitted to
    -- return 3, and JSONEncode is permitted to stop there, silently dropping
    -- the `joints/1` declaration that is the ENTIRE reason this is a version
    -- bump: it is what makes an old reader refuse a file it would otherwise
    -- misparse. MEASURED as a real hole (#t=3, maxKey=5, count=4) by
    -- verify_joint_survival.py arm D, 2026-08-18. Appending cannot produce a
    -- hole no matter which conditions fire.
    local requiredFeatures = { "frame/4", "slots/1", "presence/1" }
    if self.cfg.ELIDE_UNCHANGED ~= false then
        requiredFeatures[#requiredFeatures + 1] = "unchanged/1"
    end
    if jointsOn then
        requiredFeatures[#requiredFeatures + 1] = "joints/1"
    end
    local header = {
        format       = _recFormat(self.cfg),
        formatMajor  = jointsOn and 5 or 4,
        -- A reader that meets an unknown string here MUST REFUSE the file
        -- rather than render something subtly wrong (REPLAY_FORMAT A3/§2.3).
        requiredFeatures = requiredFeatures,
        recorder     = ROCORDER_VERSION,
        placeId      = self.placeId,
        placeName    = self.placeName,
        jobId        = game.JobId,
        startedAt    = self.startedAt,
        -- `tickRate` is now explicitly a REQUEST, not a delivery claim. What
        -- was achieved is in the #H records and in the meta sidecar. v3's
        -- header said 30 and the file delivered 19.19 distinct samples per
        -- second; nothing on disk recorded that.
        tickRate     = self.cfg.TICK_RATE,
        tickRateMeaning = "requested sampling ceiling; see meta.achievedHz and the #H records",
        frameCadence = "distinct-samples-only",
        -- Both frame timestamps and every lifetime in the .rig.json are now on
        -- this one clock (G15). v3 stamped frames with the SCHEDULED slot time
        -- and lifetimes with the ACTUAL heartbeat time.
        timeBase     = "sample-clock-seconds-since-start",
        timePrecision = 4,
        posPrecision = self.cfg.POS_PRECISION,
        rotPrecision = self.cfg.ROT_PRECISION,
        captureMode  = "parts-posquat",
        rigFile      = self.rigFilename,
        metaFile     = self.metaFilename,
        debugFile    = self.debugEnabled and self.debugFilename or nil,
        sources      = {
            playerParts = self.cfg.SRC_PLAYER_PARTS and true or false,
            camera      = self.cfg.SRC_CAMERA      and true or false,
            viewmodel   = self.cfg.CAPTURE_VIEWMODEL ~= false,
            subjects    = self.cfg.SRC_SUBJECTS ~= false,
        },
        -- ANNOTATION record tags present in this file. Deliberately NOT in
        -- requiredFeatures: a reader that skips every one of them decodes
        -- exactly what it decoded before they existed.
        annotations   = { "H", "M", "R", "O" },
        -- [2.3.0/POLICY]
        capturePolicy = _capturePolicy(self.cfg),
        -- [2.3.0/STREAM]
        streaming     = _streamingReport(scanStats),
        columns       = { "px","py","pz","qx","qy","qz","qw" },
        cameraColumns = { "px","py","pz","qx","qy","qz","qw","fov" },
        -- [2.5.0/JOINTS] Present ONLY on a /5 file. A reader that finds this
        -- key absent is reading a file with no joint section; a reader that
        -- finds it present but does not understand `joints/1` has already been
        -- told to refuse by requiredFeatures.
        jointColumns  = jointsOn and { "px","py","pz","qx","qy","qz","qw" } or nil,
        jointSource   = jointsOn and "Motor6D.Transform" or nil,
        roster        = roster,
    }
    local s = HttpService:JSONEncode(header) .. "\n"
    self.bytesWritten = #s
    pcall(writefile, self:_path(self.filename), s)
    if self.debugEnabled then
        pcall(writefile, self:_path(self.debugFilename),
            fmt("ROCORDER %s debug log for %s\n", ROCORDER_VERSION, self.filename))
        self:debugLog(fmt(
            "START tickRate=%d posPrec=%d rotPrec=%d maxCatchup=%.1fs maxDistance=%d "
         .. "IR=%s IRbuf=%ds",
            self.cfg.TICK_RATE, self.cfg.POS_PRECISION, self.cfg.ROT_PRECISION,
            self.cfg.MAX_CATCHUP_SEC, self.cfg.MAX_DISTANCE,
            tostring(self.cfg.IR_ENABLED), self.cfg.IR_BUFFER_SEC))
        -- Extractor backend status: did the Actor scaffold (1.9.18+) load,
        -- or are we on the serial fallback? Persisted to the debug log so
        -- we don't need the Roblox dev console to know which path is live.
        -- [2.3.0/POLICY] + [2.3.0/STREAM] echoed at Start, so a user reading
        -- the debug log alone knows what this file was allowed to contain.
        local pol = header.capturePolicy
        self:debugLog(fmt(
            "CAPTURE POLICY subjects=%s kinds=%s radius=%s leave=%.0f "
         .. "maxParts=%s maxSubjects=%s discoverEvery=%ss playersAlways=true",
            tostring(pol.subjectsEnabled), tostring(pol.subjectKinds),
            tostring(pol.radiusStuds), pol.leaveRadiusStuds or 0,
            tostring(pol.maxSubjectParts), tostring(pol.maxSubjects),
            tostring(pol.discoverIntervalSec)))
        local st = header.streaming
        self:debugLog(fmt(
            "STREAMING enabled=%s targetRadius=%s players=%s charsVisible=%s "
         .. "humanoids=%s nonPlayer=%s rigsResolved=%s rigsUNRESOLVED=%s",
            tostring(st.enabled), tostring(st.targetRadius),
            tostring(st.playersInServer), tostring(st.charactersVisible),
            tostring(st.humanoidsInWorld), tostring(st.humanoidsNonPlayer),
            tostring(st.rigsResolved), tostring(st.rigsUnresolved)))
        if st.enabled == true then
            self:debugLog("*** StreamingEnabled is TRUE. A client-side "
                .. "recorder cannot record what the server never replicated. "
                .. "Every count in this file is a statement about THIS CLIENT.")
        end
        -- [2.4.1/STREAMHONEST] D-7: WARN, NEVER CHANGE. The quality setting
        -- gates streaming distance (T2-25), so it is an upstream cause of how
        -- much of the world this file contains — and it MOVED mid-session in
        -- the one live streaming capture on disk. Say it out loud at Start so
        -- the number is in the log even if nobody opens the meta sidecar.
        local gq = st.graphics or {}
        self:debugLog(fmt(
            "GRAPHICS saved=%s numeric=%s auto=%s renderQuality=%s "
         .. "(RO3D does NOT change this — D-7)",
            tostring(gq.savedQualityLevel), tostring(gq.graphicsQualityLevel),
            tostring(gq.isUsingAutoQuality), tostring(gq.masterQualityRender)))
        if st.enabled == true and gq.isUsingAutoQuality == true then
            self:debugLog("*** StreamingEnabled AND automatic graphics "
                .. "quality: the streaming radius can move DURING this "
                .. "recording without anything in the game changing. "
                .. "Completeness is not comparable across the session.")
        end
        self:debugLog(fmt("EXTRACTOR backend=%s%s",
            _G.ROCORDER_ACTOR_OK and "actor-parallel" or "serial",
            (_G.ROCORDER_ACTOR_OK == false and _G.ROCORDER_ACTOR_ERR)
                and (" (actor probe failed: " .. _G.ROCORDER_ACTOR_ERR .. ")")
                or ""))
    end
end

-- One in-band record line. Every declaration, health counter and end marker
-- goes through here, into the SAME append-only buffer as the frames, so the
-- .rec is prefix-valid: truncate it anywhere and everything before the cut is
-- still a complete, self-describing recording (fix 4 — the crash inversion).
function Session:writeRecord(tag, obj)
    local ok, js = pcall(function() return HttpService:JSONEncode(obj) end)
    if not ok then
        self.recordErrors += 1
        self:debugLog(fmt("*** RECORD ENCODE FAILED tag=%s: %s", tag, tostring(js)))
        return false
    end
    self.buffer[#self.buffer + 1] = "#" .. tag .. " " .. js
    self.recordCount += 1
    return true
end

-- In-band health record. This is what makes an unhealthy session impossible to
-- mistake for a clean one: the achieved rate, the padding, the gaps, the flush
-- failures and the clock skew are written INTO the recording, periodically, so
-- they survive a crash and cannot be reconstructed wrongly afterwards.
function Session:writeHealth(t)
    local el = self:elapsed()
    -- 2.3.0 discovery counters. The workspace walk has NEVER been measured in
    -- a game this recorder will be pointed at (the survey's walk was a
    -- different script, run twice, not on a sampling budget), so its cost goes
    -- into the file rather than into a comment claiming it is cheap.
    local tr = self.tracker
    -- [2.5.2/ROSTER]  The discovery counters used to be built HERE, inline, and
    -- the Record tab could not show them without a second copy of this table.
    -- A second copy is how three headers in this file ended up claiming code
    -- that did not exist. There is now one producer, `Tracker:healthCounters`,
    -- and this record and the panel are the same object by construction.
    local disc = tr and tr:healthCounters() or nil
    -- [2.5.0/JOINTS]  THE ALARM FOR THE FAILURE THIS FEATURE CAN HAVE.
    --
    -- `Motor6D.Transform` is written by the Animator. Nothing in this project
    -- has ever run in a live client, so whether it reads back as the animated
    -- pose or as identity on the recording client is UNVERIFIED. If it reads
    -- identity, joint capture writes 15 columns of nothing per rig per frame
    -- and every other number in the file looks healthy — the exact shape of
    -- failure this codebase keeps producing.
    --
    -- So the count of joint columns written and the count that were NOT the
    -- identity pose both go into the recording, per health tick. On the first
    -- live /5 recording, `jointCols > 0 and jointMoved == 0` is the feature
    -- being broken, stated by the artifact, with no inference required. It is
    -- deliberately two counters and not a ratio: a ratio of 0/0 is a judgement
    -- and these are observations.
    local jointHealth = tr and (tr.jointCols or 0) > 0 and {
        cols  = tr.jointCols,
        moved = tr.jointMoved or 0,
        source = "Motor6D.Transform",
    } or nil
    self:writeRecord("H", {
        t         = t,
        discovery = disc,
        joints    = jointHealth,
        frames    = self.tickCount,
        slots     = self.slotCount,
        pad       = self.padSlots,
        achievedHz = el > 0 and (self.tickCount / el) or 0,
        declaredHz = self.cfg.TICK_RATE,
        gaps      = self.gapCount,
        stalls    = self.stallCount,
        flushFail = self.flushFailures,
        recErr    = self.recordErrors,
        skewN     = self.skewN,
        skewMean  = self.skewN > 0 and (self.skewSum / self.skewN) or 0,
        skewMax   = self.skewMax,
        skewHist  = self.skewHist,
        bytes     = self.bytesWritten,
    })
end

-- `snapshot` is an array of entity records from Tracker:_entityRecord, plus at
-- most one { cam = "cam:..." }. `slots` is how many TICK SLOTS this one real
-- sample stands for — v3 wrote `slots` byte-identical copies of this line
-- (36.028% of the Rivals file); /4 writes the line once and says *<slots>.
function Session:writeFrame(t, snapshot, slots)
    slots = slots or 1
    local elide = self.cfg.ELIDE_UNCHANGED ~= false
    -- KEYFRAME. Eliding unchanged columns makes a frame depend on the frame
    -- before it, which would cost the reader random access — and the MVP hub's
    -- whole design is "seek, do not stream". So every KEYFRAME_SEC seconds one
    -- frame writes every entity in full and is marked with a trailing "!". A
    -- decoder may begin at any "!" frame; between them it must carry state.
    local isKey = (not elide) or self.forceFull
                  or (t - (self.keyAt or -1e9)) >= (self.cfg.KEYFRAME_SEC or 5.0)
    local n = #snapshot
    local line = table.create and table.create(n + 1) or {}
    line[1] = ((slots > 1) and fmt("F%.4f*%d", t, slots) or fmt("F%.4f", t))
              .. (isKey and "!" or "")
    local nl = 1
    for i = 1, n do
        local e = snapshot[i]
        if e.cam then
            nl += 1; line[nl] = e.cam
        elseif isKey or self.entSeen[e.uid] ~= e.rev then
            -- Full form: presence bitmap only, every present slot spelled out.
            -- Forced on the first frame of the file and on every revision roll,
            -- because the reader has no carry-forward state for either.
            nl += 1; line[nl] = e.full
            self.entSeen[e.uid] = e.rev
        else
            local ns = e.n
            local present, changed, poses = e.present, e.changed, e.poses
            local same = {}
            local out = {}
            local no, anyAbsent, anySame = 0, false, false
            for k = 1, ns do
                if present[k] then
                    if changed[k] then
                        no += 1; out[no] = poses[k]
                    else
                        same[k] = true; anySame = true
                    end
                else
                    anyAbsent = true
                end
            end
            -- [2.5.0/JOINTS] The joint section, built by the same rules on the
            -- joint index space. It is APPENDED to the entity token behind a
            -- "^" rather than written as a separate `#K` line, deliberately:
            -- a second per-frame line would have its own time key and its own
            -- keyframe state, i.e. two places that have to agree about one
            -- entity in one frame — and every identity defect this format has
            -- had (D-A, D-B) was two places disagreeing. "^" appears in
            -- neither base64url nor the separator set (; : | ~ * , !).
            local jsec = ""
            if e.jn then
                local jn2 = e.jn
                local jp, jc, jposes = e.jPresent, e.jChanged, e.jPoses
                local jsame, jout = {}, {}
                local jo, jAbsent, jSame = 0, false, false
                for k = 1, jn2 do
                    if jp[k] then
                        if jc[k] then
                            jo += 1; jout[jo] = jposes[k]
                        else
                            jsame[k] = true; jSame = true
                        end
                    else
                        jAbsent = true
                    end
                end
                jsec = "^" .. (jAbsent and packBits(jp, jn2) or "") .. "~"
                    .. (jSame and packBits(jsame, jn2) or "") .. ":"
                    .. table.concat(jout, "|", 1, jo)
            end
            nl += 1
            line[nl] = tostring(e.uid) .. "~" .. tostring(e.rev) .. "~"
                    .. (anyAbsent and packBits(present, ns) or "") .. "~"
                    .. (anySame and packBits(same, ns) or "") .. ":"
                    .. table.concat(out, "|", 1, no)
                    .. jsec
        end
    end
    self.buffer[#self.buffer + 1] = table.concat(line, ";")
    self.tickCount += 1
    self.slotCount += slots
    self.padSlots  += (slots - 1)
    if isKey then self.keyAt = t; self.keyCount += 1 end
    self.forceFull = false
end

function Session:flush()
    if #self.buffer == 0 then return end
    local chunk = table.concat(self.buffer, "\n") .. "\n"
    local ok, err = pcall(appendfile, self:_path(self.filename), chunk)
    if ok then
        self.bytesWritten = self.bytesWritten + #chunk
        table.clear(self.buffer)
    else
        self.flushFailures += 1
        self:debugLog(fmt("*** FLUSH FAILED (%d so far): %s — kept %d lines for retry",
            self.flushFailures, tostring(err), #self.buffer))
    end
end

function Session:debugLog(msg)
    if not self.debugEnabled then return end
    local t = self.startClock > 0 and (os.clock() - self.startClock) or 0
    self.debugBuffer[#self.debugBuffer + 1] = fmt("[t=%7.3f] %s", t, msg)
end

function Session:flushDebug()
    if not self.debugEnabled or #self.debugBuffer == 0 then return end
    local chunk = table.concat(self.debugBuffer, "\n") .. "\n"
    local ok = pcall(appendfile, self:_path(self.debugFilename), chunk)
    if ok then table.clear(self.debugBuffer) end
end

function Session:writeRig(rigData)
    local ok = pcall(writefile, self:_path(self.rigFilename),
        HttpService:JSONEncode(rigData))
    return ok
end

-- Sidecar meta file. Written TWICE now (fix 4): once at Start with
-- complete=false, and again at Stop with complete=true. v3 wrote it only at
-- Stop, so a crashed session was indistinguishable from an ordinary one in the
-- Files tab — it listed normally and died at import.
--
-- `complete` may never be written without `completeBasis` naming the check
-- that produced it (REPLAY_FORMAT §2.3).
function Session:buildMeta(complete)
    local el = self:elapsed()
    return {
        format      = META_FORMAT,
        recFile     = self.filename,
        recorder    = ROCORDER_VERSION,
        recFormat   = _recFormat(self.cfg),
        placeId     = self.placeId,
        placeName   = self.placeName,
        jobId       = game.JobId,
        startedAt   = self.startedAt,
        endedAt     = complete and os.time() or nil,
        durationSec = el,
        frameCount  = self.tickCount,
        slotCount   = self.slotCount,
        padSlots    = self.padSlots,
        keyFrames   = self.keyCount,
        keyframeSec = self.cfg.KEYFRAME_SEC,
        byteCount   = self.bytesWritten,
        tickRate    = self.cfg.TICK_RATE,
        -- THE number v3 never wrote down. Rivals declared 30 and delivered
        -- 19.1925; nothing on disk said so.
        achievedHz  = el > 0 and (self.tickCount / el) or 0,
        gapCount    = self.gapCount,
        stallCount  = self.stallCount,
        flushFailures = self.flushFailures,
        recordCount = self.recordCount,
        recordErrors  = self.recordErrors,
        skew        = {
            n    = self.skewN,
            mean = self.skewN > 0 and (self.skewSum / self.skewN) or 0,
            max  = self.skewMax,
            hist = self.skewHist,
            edges = SKEW_EDGES,
        },
        complete    = complete and true or false,
        completeBasis = complete
            and "Stop() ran: buffer flushed, rig written, meta rewritten"
            or  "written at Start; Stop has not run. If you see this on disk "
             .. "the recording was interrupted — run rec_recover.py on the .rec",
        sources     = {
            playerParts = self.cfg.SRC_PLAYER_PARTS and true or false,
            camera      = self.cfg.SRC_CAMERA      and true or false,
            viewmodel   = self.cfg.CAPTURE_VIEWMODEL ~= false,
            subjects    = self.cfg.SRC_SUBJECTS ~= false,
        },
        -- [2.3.0/POLICY] / [2.3.0/STREAM]. Duplicated from the header on
        -- purpose: `.meta.json` is what the Files tab and every offline tool
        -- read first, and a crashed session may have a meta and a truncated
        -- header-only .rec.
        capturePolicy = _capturePolicy(self.cfg),
        streaming   = _streamingReport(self.tracker and self.tracker.scanStats),
        discovery   = self.tracker and {
            scans          = self.tracker.scanCount,
            lastScanMs     = self.tracker.scanMs,
            subjectsTracked = self.tracker.subjectsSeen,
            subjectsOverCap = self.tracker.subjectsCapped,
            originUnreadableTicks = self.tracker.originUnreadableTicks,
            stats          = self.tracker.scanStats,
        } or nil,
    }
end

function Session:writeMeta(complete)
    pcall(writefile, self:_path(self.metaFilename),
        HttpService:JSONEncode(self:buildMeta(complete)))
end

function Session:elapsed() return os.clock() - self.startClock end

-- Stable closure so the per-tick declaration drain does not allocate.
function Session:recordSink()
    if not self._sink then
        local me = self
        self._sink = function(tag, obj) return me:writeRecord(tag, obj) end
    end
    return self._sink
end

----------------------------------------------------------------
-- Replay — circular buffer of the last N seconds of frames.
----------------------------------------------------------------
local Replay = {}; Replay.__index = Replay

function Replay.new(maxSec, tickRate)
    return setmetatable({
        maxFrames = math.max(1, math.ceil(maxSec * tickRate)),
        tickRate  = tickRate,
        buf       = {},
        head      = 1,
        count     = 0,
    }, Replay)
end

function Replay:reconfigure(maxSec, tickRate)
    local newMax = math.max(1, math.ceil(maxSec * tickRate))
    if newMax == self.maxFrames and tickRate == self.tickRate then return end
    self.maxFrames = newMax
    self.tickRate = tickRate
    self.buf = {}
    self.head = 1
    self.count = 0
end

function Replay:push(t, snapshot, slots)
    local i = ((self.head - 1) % self.maxFrames) + 1
    self.buf[i] = { t = t, snapshot = snapshot, slots = slots or 1 }
    self.head = i + 1
    if self.count < self.maxFrames then self.count = self.count + 1 end
end

function Replay:clear() self.buf = {}; self.head = 1; self.count = 0 end

function Replay:seconds()
    if self.count < 2 then return 0 end
    -- compute oldest..newest spread
    local newestIdx = self.head - 1; if newestIdx < 1 then newestIdx = self.maxFrames end
    local oldestIdx
    if self.count < self.maxFrames then oldestIdx = 1
    else oldestIdx = self.head end
    if oldestIdx > self.maxFrames then oldestIdx = oldestIdx - self.maxFrames end
    local newest = self.buf[newestIdx]
    local oldest = self.buf[oldestIdx]
    if not (newest and oldest) then return 0 end
    return math.max(0, newest.t - oldest.t)
end

-- Save the last `seconds` seconds (or all available if seconds == nil) to disk.
-- `rigData` is built from the Tracker by the caller. Returns the saved filename
-- or nil + error string.
function Replay:save(folder, cfg, rigData, lastSeconds)
    if self.count == 0 then return nil, "buffer is empty" end

    -- ordered list of frames, oldest first
    local frames = {}
    if self.count < self.maxFrames then
        for i = 1, self.count do frames[#frames + 1] = self.buf[i] end
    else
        for i = self.head, self.maxFrames do frames[#frames + 1] = self.buf[i] end
        for i = 1, self.head - 1 do frames[#frames + 1] = self.buf[i] end
    end
    if #frames == 0 then return nil, "buffer empty after order" end

    local newestT = frames[#frames].t
    local cutoffT = lastSeconds and (newestT - lastSeconds) or -math.huge
    -- drop frames older than cutoff
    local kept = {}
    for _, f in ipairs(frames) do
        if f.t >= cutoffT then kept[#kept + 1] = f end
    end
    if #kept == 0 then return nil, "no frames in window" end

    local t0 = kept[1].t
    local clipDuration = newestT - t0
    -- 1.24.0: human-readable name + per-clip subfolder, same as Session.new.
    local base = newRecordingBase("clip")
    local recFolder = recordingFolderPath(base)
    if not isfolder(RECORDINGS_FOLDER) then pcall(makefolder, RECORDINGS_FOLDER) end
    if not isfolder(recFolder) then pcall(makefolder, recFolder) end
    -- Redirect later writes to the subfolder by overriding the `folder`
    -- argument we received.
    folder = recFolder
    local recName = base .. ".rec"
    local rigName = base .. ".rig.json"

    -- ============================================================
    -- Time-shift the rig data into clip-local time [0, duration].
    -- ============================================================
    -- The frames we write below have been normalized to start at 0
    -- (`f.t - t0`), but the rigData we received still has revision
    -- `fromT` / `toT` and per-part `partSpans` in session-relative
    -- (or script-relative in IR-only mode) absolute time. Without
    -- shifting, the importer would key off frame t=5 looking for a
    -- revision whose fromT is, say, 47.3 — every life would appear
    -- empty and per-part visibility would key off the wrong frames.
    --
    -- We must NOT mutate the incoming rigData in place — its
    -- revision tables are shared by reference with the tracker's
    -- live `entry.lifeHistory` (see Tracker:_rebuildRefs +
    -- Tracker:rigData), so mutating would corrupt the tracker for
    -- subsequent recordings or rigData calls. Build a shallow clone
    -- down to the partSpans level instead.
    local function _shiftSpan(s)
        local a = math.max(0, (s[1] or 0) - t0)
        if s[2] == nil then return { a } end
        local b = math.min(clipDuration, s[2] - t0)
        if b <= a then return nil end  -- entirely outside window
        return { a, b }
    end
    local shiftedRig = {
        format     = rigData.format,
        recFile    = recName,
        capturedAt = rigData.capturedAt,
        players    = {},
    }
    for uidStr, p in pairs(rigData.players or {}) do
        local revs = p.revisions or {}
        local kept_revs = {}
        for _, rev in ipairs(revs) do
            local rFrom = rev.fromT or 0
            local rTo = rev.toT  -- may be nil (live life)
            -- Drop revisions whose window doesn't overlap [t0, newestT].
            local startsAfterClip = rFrom > newestT
            local endsBeforeClip  = (rTo ~= nil) and (rTo < t0)
            if not (startsAfterClip or endsBeforeClip) then
                local newRev = {
                    rev             = rev.rev,
                    fromT           = math.max(0, rFrom - t0),
                    toT             = (rTo == nil) and nil
                                       or math.min(clipDuration, rTo - t0),
                    rigType         = rev.rigType,
                    parts           = rev.parts,
                    joints          = rev.joints,
                    clothing        = rev.clothing,
                    characterMeshes = rev.characterMeshes,
                    externalParts   = rev.externalParts,
                    bindPose        = rev.bindPose,
                    isViewmodel     = rev.isViewmodel,
                    sourcePath      = rev.sourcePath,
                }
                if rev.partSpans then
                    local newSpans = {}
                    for i, partList in ipairs(rev.partSpans) do
                        local newList = {}
                        for _, span in ipairs(partList) do
                            local sh = _shiftSpan(span)
                            if sh then newList[#newList + 1] = sh end
                        end
                        newSpans[i] = newList
                    end
                    newRev.partSpans = newSpans
                end
                kept_revs[#kept_revs + 1] = newRev
            end
        end
        -- Skip players whose every revision was dropped (entry was in the
        -- player list only because of an older sighting outside the window).
        if #kept_revs > 0 then
            shiftedRig.players[uidStr] = {
                userId      = p.userId,
                name        = p.name,
                displayName = p.displayName,
                revisions   = kept_revs,
                kind        = p.kind,
                subjectPath = p.subjectPath,
            }
        end
    end
    rigData = shiftedRig
    -- ============================================================

    -- roster taken from the rigData we received
    local roster = {}
    for uidStr, rig in pairs(rigData.players) do
        roster[#roster + 1] = {
            userId      = tonumber(uidStr) or rig.userId,
            name        = rig.name,
            displayName = rig.displayName,
        }
    end

    local placeName = lookupGameName(game.PlaceId)
    local metaName  = base .. ".meta.json"
    local duration  = newestT - t0
    -- [2.5.0/FEATHOLE] Same append-built list as Session:writeHeader, for the
    -- same reason; an IR clip is written WITHOUT elision so `unchanged/1` is
    -- never in it, but `joints/1` conditionally is, and a conditional entry in
    -- a constructor is exactly the hole this rule exists to forbid.
    local jointsOn = cfg.CAPTURE_JOINTS == true
    local requiredFeatures = { "frame/4", "slots/1", "presence/1" }
    if jointsOn then
        requiredFeatures[#requiredFeatures + 1] = "joints/1"
    end
    local header = {
        format        = _recFormat(cfg),
        -- [2.5.0/FEATHOLE] DERIVED, never a literal. This was a bare `4`
        -- for the major while `format` came from `_recFormat(cfg)`, so an
        -- Instant-Replay clip recorded with CAPTURE_JOINTS on declared
        -- "ROCORDER/5" and major 4 IN THE SAME OBJECT -- a file whose own
        -- header disagrees about whether a reader may parse it. Both now come
        -- from one place.
        formatMajor   = jointsOn and 5 or 4,
        -- An IR clip is written WITHOUT the `unchanged` elision: the ring
        -- buffer holds pre-rendered, self-contained entity rows, so a clip can
        -- never reference a pose that fell out of the window before it was
        -- saved. That costs the clip 16.797% of its part-columns (MEASURED on
        -- Rivals) and buys the guarantee that any window is decodable alone.
        requiredFeatures = requiredFeatures,
        recorder      = ROCORDER_VERSION,
        placeId       = game.PlaceId,
        placeName     = placeName,
        jobId         = game.JobId,
        startedAt     = os.time(),
        tickRate      = cfg.TICK_RATE,
        tickRateMeaning = "requested sampling ceiling; see meta.achievedHz",
        frameCadence  = "distinct-samples-only",
        timeBase      = "sample-clock-seconds-since-clip-start",
        timePrecision = 4,
        posPrecision  = cfg.POS_PRECISION,
        rotPrecision  = cfg.ROT_PRECISION,
        captureMode   = "parts-posquat",
        rigFile       = rigName,
        metaFile      = metaName,
        source        = "instant-replay",
        clipSeconds   = duration,
        -- A clip carries NO `#R` / `#O`: the ring buffer stores rendered rows,
        -- not the transitions that produced them, so synthesising them at save
        -- time would be inference dressed as a record. `annotations` says
        -- exactly which tags this file can contain. [2.3.0/POLICY]
        annotations   = { "M" },
        capturePolicy = _capturePolicy(cfg),
        streaming     = _streamingReport(nil),
        columns       = { "px","py","pz","qx","qy","qz","qw" },
        cameraColumns = { "px","py","pz","qx","qy","qz","qw","fov" },
        -- [2.5.0/JOINTS] Present ONLY on a /5 file. A reader that finds this
        -- key absent is reading a file with no joint section; a reader that
        -- finds it present but does not understand `joints/1` has already been
        -- told to refuse by requiredFeatures.
        jointColumns  = (cfg.CAPTURE_JOINTS == true) and { "px","py","pz","qx","qy","qz","qw" } or nil,
        jointSource   = (cfg.CAPTURE_JOINTS == true) and "Motor6D.Transform" or nil,
        roster        = roster,
    }

    local lines = { HttpService:JSONEncode(header) }
    -- In-band declarations, synthesised from the (already time-shifted)
    -- rigData, so a clip is exactly as self-describing and as recoverable as a
    -- live recording.
    local function rc(tag, obj)
        local ok, js = pcall(function() return HttpService:JSONEncode(obj) end)
        if ok then lines[#lines + 1] = "#" .. tag .. " " .. js end
    end
    -- ============================================================
    -- SLOT DECLARATIONS ARE EMITTED LAZILY, AT THE WIDTH EACH FRAME USED.
    --
    -- This used to be one `#P` per revision carrying `rv.parts` — and
    -- `rv.parts` is a LIVE REFERENCE to `entry.rig.parts`, which
    -- `_appendNewParts` grows in place roughly once a second. So the clip
    -- declared the width at SAVE time while its buffered rows were rendered by
    -- `_entityRecord` at PUSH time, with an EMPTY presence bitmap whenever
    -- nothing was absent — i.e. "all N declared slots are present". Any entity
    -- that gained a part inside the ring-buffer window therefore produced rows
    -- carrying fewer poses than the declaration asked for, and the whole clip
    -- was refused at its FIRST frame.
    --
    -- MEASURED 2026-08-15, on a clip built to the exact shape this function
    -- wrote (6 slots at push, 8 declared at save): v4codec's reference decoder
    -- "bitmaps ask for 8 poses, the line carries 6"; mvp/hub/rec_window.py
    -- raised RecFormatError on frame 0; validate_live.py reported "no frames at
    -- all". Under /3 the same clip merely had a narrow row and still imported.
    --
    -- The buffered record still carries its own width (`e.n`, set by
    -- _entityRecord at push time), so the width is recoverable exactly. A later
    -- `#P` for the same (u, r) supersedes/extends the earlier one, which is
    -- already how mid-recording appends reach the stream.
    -- ============================================================
    local partsOf, declaredN = {}, {}
    -- [2.5.0/JLAZY] `#J`, like `#P`, is declared at the width the NEXT FRAME
    -- ACTUALLY USES. See the long note below declareUpTo.
    local jointsOf, declaredJ = {}, {}
    for uidStr, p in pairs(rigData.players) do
        local uidN = tonumber(uidStr) or p.userId
        for ri, rv in ipairs(p.revisions or {}) do
            local r = rv.rev or (ri - 1)
            partsOf[uidN .. "/" .. r] = rv.parts or {}
            rc("E", { u = uidN, r = r, t = rv.fromT or 0,
                      k = p.kind
                          or ((uidN == VIEWMODEL_UID) and "viewmodel" or "player"),
                      rt = rv.rigType, n = p.name, d = p.displayName,
                      src = rv.sourcePath or p.subjectPath })
            -- [2.5.0/JLAZY]  TWO SHAPES, AND THEY ARE EXCLUSIVE BY
            -- CONSTRUCTION. A clip must never carry both for the same (u, r).
            --
            -- JOINTS ON -- STASHED, NOT EMITTED. `rv.joints` is a LIVE
            -- REFERENCE to `entry.rig.joints`, which `_mergeJoints` grows in
            -- place; emitting it here declared the SAVE-time width over rows
            -- rendered at PUSH time -- the identical defect `#P` was fixed for
            -- on 2026-08-15, one field over. MEASURED in the first live
            -- recording: the viewmodel's joint graph went 9 -> 5 -> 6 -> 8 ->
            -- 11 inside ONE revision, and a clip spanning that growth was
            -- refused at its first frame ("bitmaps ask for 11 poses, the
            -- section carries 9"). declareJointsUpTo emits it instead.
            --
            -- JOINTS OFF -- EMITTED WHOLE, RIGHT HERE, exactly where 2.4.4 and
            -- 8814338 emitted it. No frame line on the `/4` path references a
            -- joint index at all, so there is no width to get wrong; the `#J`
            -- is pure bind-graph payload and the importer needs it to parent
            -- the rig. WITHOUT THIS BRANCH A `/4` CLIP CARRIES ZERO `#J`,
            -- because `e.jn` is nil on every `/4` row and the lazy declarer
            -- below is gated on it -- so a viewmodel imports as loose parts
            -- and a player rig on a name-guessed 15-link skeleton with no
            -- captured C0/C1. MEASURED by driving this exact region in a Lua
            -- VM against all three builds: 2.4.4 and 8814338 emit E,J,P and
            -- the working tree emitted E,P
            -- (evidence/replay/recorder_v2/joints_r16h/verify_ir_declare.py
            -- arm 1, 2026-08-18).
            --
            -- `cfg.CAPTURE_JOINTS` is re-read HERE rather than reusing the
            -- header's `jointsOn` local 90 lines up, so which shape this block
            -- writes is decidable from the declaration region alone -- which
            -- is what lets a gate drive BOTH branches of it. The bug above was
            -- invisible for exactly as long as no gate could.
            jointsOf[uidN .. "/" .. r] = rv.joints or {}
            if cfg.CAPTURE_JOINTS ~= true
               and rv.joints and #rv.joints > 0 then
                rc("J", { u = uidN, r = r, t = rv.fromT or 0, j = rv.joints })
            end
            if rv.toT ~= nil then rc("C", { u = uidN, r = r, t = rv.toT }) end
        end
    end
    -- Declare slots [have+1 .. want] for (u, r), straight before the frame line
    -- that references them. `all` may be short (or absent) if the clip window
    -- filter dropped the revision this uid was on; a placeholder keeps the file
    -- decodable and self-describing instead of silently unreadable.
    local function declareUpTo(uidN, r, want, tRel)
        local key = uidN .. "/" .. r
        local have = declaredN[key] or 0
        if want <= have then return end
        local all = partsOf[key] or {}
        local ps = {}
        for i = have + 1, want do
            ps[#ps + 1] = all[i] or {
                name = "slot" .. tostring(i - 1), className = "Part",
                shape = "Block", size = { 1, 1, 1 }, color = { 0.5, 0.5, 0.5 },
                transparency = 0,
            }
        end
        rc("P", { u = uidN, r = r, t = tRel, f = have, p = ps })
        declaredN[key] = want
    end
    -- [2.5.0/JLAZY]  THE SAME RULE ON THE JOINT INDEX SPACE.
    --
    -- Declare joints [have+1 .. want] for (u, r) straight before the frame
    -- line that references them, carrying the append offset `f` exactly as
    -- `#P` does. `want` is the buffered record's OWN `e.jn`, set by
    -- `_entityRecord` at PUSH time, so the width is recoverable exactly and
    -- never inferred from a table that has since grown.
    --
    -- A joint index with no entry in `jointsOf` gets a PLACEHOLDER rather than
    -- being skipped: skipping would renumber every joint after it, and joint
    -- identity IS the index ([2.5.0/JIDENT]). The placeholder declares both
    -- endpoints as slot -1, which is the format's existing "reaches outside
    -- the tracked set" encoding -- honest about naming nothing rather than
    -- inventing a name. This can only fire when the clip window filter dropped
    -- the revision, the same case declareUpTo's part placeholder covers.
    local function declareJointsUpTo(uidN, r, want, tRel)
        local key = uidN .. "/" .. r
        local have = declaredJ[key] or 0
        if want <= have then return end
        local all = jointsOf[key] or {}
        local js = {}
        for i = have + 1, want do
            js[#js + 1] = all[i] or {
                name = "joint" .. tostring(i - 1),
                part0Slot = -1, part1Slot = -1,
                part0 = "?", part1 = "?",
                c0 = { 0,0,0, 1,0,0, 0,1,0, 0,0,1 },
                c1 = { 0,0,0, 1,0,0, 0,1,0, 0,0,1 },
            }
        end
        rc("J", { u = uidN, r = r, t = tRel, f = have, j = js })
        declaredJ[key] = want
    end
    for _, f in ipairs(kept) do
        local sl = f.slots or 1
        local tRel = f.t - t0
        for i = 1, #f.snapshot do
            local e = f.snapshot[i]
            if not e.cam and e.uid and e.n and e.n > 0 then
                declareUpTo(e.uid, e.rev or 0, e.n, math.max(0, tRel))
                -- [2.5.0/JLAZY] THE JOINTS-ON SHAPE ONLY. `e.jn` is nil on
                -- every `/4` row, so this used to be "a single nil test on the
                -- path a joints-off clip takes" -- true, and it was also the
                -- whole bug: a nil test is not a policy, and it silently
                -- deleted the `/4` bind graph that was emitted eagerly for two
                -- versions. The flag is now tested EXPLICITLY, beside the
                -- eager emit it is exclusive with, so neither shape can be
                -- reached by accident.
                if cfg.CAPTURE_JOINTS == true and e.jn and e.jn > 0 then
                    declareJointsUpTo(e.uid, e.rev or 0, e.jn,
                                      math.max(0, tRel))
                end
            end
        end
        -- Every row in a clip is `e.full` — presence bitmap only, every present
        -- slot spelled out, nothing elided — so every clip frame IS a keyframe
        -- and must say so. Session:writeFrame already marks every frame "!"
        -- when ELIDE_UNCHANGED is off, for exactly this reason; the clip writer
        -- did not, so a clip carried ZERO keyframes, which validate_live.py
        -- hard-fails and which defeats the hub's seek-to-the-nearest-keyframe
        -- window builder.
        local row = { ((sl > 1) and fmt("F%.4f*%d", tRel, sl)
                                 or fmt("F%.4f", tRel)) .. "!" }
        for i = 1, #f.snapshot do
            local e = f.snapshot[i]
            row[#row + 1] = e.cam or e.full
        end
        lines[#lines + 1] = table.concat(row, ";")
    end

    -- #M end marker. Its ABSENCE is the format's "this recording was
    -- interrupted" signal (see the #M row in the record table and rec_recover),
    -- and the clip writer emitted none — so every clip's own `.meta.json` said
    -- complete=true while its `.rec` said interrupted, and rec_recover.py
    -- reported RECOVERED-from-an-interrupted-stream on a file that had been
    -- written whole in a single writefile call.
    local clipSlots = 0
    for _, f in ipairs(kept) do clipSlots = clipSlots + (f.slots or 1) end
    rc("M", {
        format      = META_FORMAT,
        recFile     = recName,
        recFormat   = _recFormat(cfg),
        recorder    = ROCORDER_VERSION,
        source      = "instant-replay",
        frameCount  = #kept,
        slotCount   = clipSlots,
        padSlots    = clipSlots - #kept,
        keyFrames   = #kept,
        durationSec = duration,
        complete    = true,
        completeBasis = "an IR clip is written in one writefile call; there is "
                     .. "no window in which it can be half-written",
    })

    local body = table.concat(lines, "\n") .. "\n"
    local ok1, err1 = pcall(writefile, folder .. "/" .. recName, body)
    if not ok1 then return nil, "writefile .rec failed: " .. tostring(err1) end
    local ok2, err2 = pcall(writefile, folder .. "/" .. rigName,
        HttpService:JSONEncode(rigData))
    if not ok2 then return nil, "writefile .rig failed: " .. tostring(err2) end

    -- meta sidecar (so the clip appears with full info in the Files tab)
    local nSlots = 0
    for _, f in ipairs(kept) do nSlots = nSlots + (f.slots or 1) end
    local meta = {
        format      = META_FORMAT,
        recFormat   = _recFormat(cfg),
        complete    = true,
        completeBasis = "an IR clip is written in one writefile call; there is "
                     .. "no window in which it can be half-written",
        slotCount   = nSlots,
        padSlots    = nSlots - #kept,
        achievedHz  = duration > 0 and (#kept / duration) or 0,
        recFile     = recName,
        recorder    = ROCORDER_VERSION,
        placeId     = game.PlaceId,
        placeName   = placeName,
        jobId       = game.JobId,
        startedAt   = header.startedAt,
        endedAt     = header.startedAt,
        durationSec = duration,
        frameCount  = #kept,
        byteCount   = #body,
        tickRate    = cfg.TICK_RATE,
        source      = "instant-replay",
        sources     = {
            playerParts = cfg.SRC_PLAYER_PARTS and true or false,
            camera      = cfg.SRC_CAMERA      and true or false,
            viewmodel   = cfg.CAPTURE_VIEWMODEL ~= false,
            subjects    = cfg.SRC_SUBJECTS ~= false,
        },
        capturePolicy = _capturePolicy(cfg),
        streaming   = _streamingReport(nil),
    }
    pcall(writefile, folder .. "/" .. metaName, HttpService:JSONEncode(meta))

    return recName, #kept, duration
end

----------------------------------------------------------------
-- Coordinator
----------------------------------------------------------------
local function notify(title, text, duration)
    pcall(function()
        StarterGui:SetCore("SendNotification",
            { Title = title, Text = text, Duration = duration or 3 })
    end)
end

local rec = {
    version       = ROCORDER_VERSION,
    cfg           = loadSettings(),
    tracker       = Tracker.new(),
    session       = nil,
    replay        = nil,         -- always present; created lazily
    encode        = nil,
    scriptStart   = os.clock(),
    nextTickAt    = 0,
    lastFlushAt   = 0,
    lastHeartbeat = 0,
    tickInterval  = 0,
    conns         = {},
    ui            = nil,
    onStateChange = nil,         -- UI hook
}
_G.ROCORDER = rec

function rec:_rebuildEncoder()
    self.encode = self.tracker:_makeEncoder(self.cfg.POS_PRECISION, self.cfg.ROT_PRECISION)
end

function rec:_ensureReplay()
    if not self.replay then
        self.replay = Replay.new(self.cfg.IR_BUFFER_SEC, self.cfg.TICK_RATE)
    end
    self.replay:reconfigure(self.cfg.IR_BUFFER_SEC, self.cfg.TICK_RATE)
end

function rec:_signalUI()
    if self.onStateChange then pcall(self.onStateChange) end
    if Indicator then Indicator:refresh() end
end

function rec:_setActive()
    self.tickInterval = 1 / self.cfg.TICK_RATE
    self.nextTickAt = os.clock()
end

function rec:Start()
    if self.session then return end
    -- [2.5.1/STARTPOS] Where the recording began, in the SAME frame of
    -- reference the radius rule uses (_captureOrigin: camera, then the local
    -- HumanoidRootPart). Purely a readout for the Record tab: a user cannot
    -- see studs, and every capture-policy question -- did I pass the leave
    -- radius, did I come back inside the enter radius -- is a question about
    -- this distance. Measuring it any other way would let the readout and the
    -- rule disagree, which is the failure this project keeps finding.
    self.startPos = (_captureOrigin())
    self:_rebuildEncoder()
    self.session = Session.new(FOLDER, self.cfg, self.cfg.DEBUG)
    local roster = {}
    local localPlayer = Players.LocalPlayer
    for _, p in ipairs(Players:GetPlayers()) do
        if self.cfg.INCLUDE_LOCAL or p ~= localPlayer then
            roster[#roster + 1] = {
                userId = p.UserId, name = p.Name, displayName = p.DisplayName,
            }
        end
    end
    -- The Session needs the Tracker to report discovery / streaming state into
    -- the health records and the meta sidecar. Set BEFORE writeHeader.
    self.session.tracker = self.tracker
    -- [2.5.0/JOINTS] The Tracker outlives the recording; its joint alarm must
    -- not. Reset BEFORE writeHeader so the `#H` in THIS file can only ever
    -- report columns THIS file contains.
    self.tracker:resetRecordingCounters()
    -- Force a discovery pass on the next tick rather than waiting out
    -- DISCOVER_INTERVAL, so a short recording still contains subjects.
    self.tracker.scanAt = 0
    -- `scanStats` is nil on the very first Start of a session — the walk is
    -- async and has not run yet. The header then carries the half of the
    -- streaming report that IS known at t=0 (players in server vs characters
    -- visible) and the meta sidecar, rewritten every HEALTH_INTERVAL and again
    -- at Stop, carries the resolved-rig reconciliation. Saying "not yet known"
    -- by omission beats stamping a zero that reads like a measurement.
    self.session:writeHeader(roster, self.tracker.scanStats)
    -- fix 4, half 1: the meta sidecar now exists from the FIRST moment, marked
    -- incomplete. If the client crashes, alt-F4s or is kicked, this file stays
    -- on disk saying so, and rec:GetRecordings surfaces it. v3 wrote nothing
    -- until Stop, so a crashed 863 MB recording listed as an ordinary one.
    self.session:writeMeta(false)
    -- fix 4, half 2: the Tracker survives across recordings (Instant Replay),
    -- so every currently-tracked entity must be re-declared into THIS file.
    self.tracker:redeclareAll()
    self.session.healthAt = os.clock()
    self.lastFlushAt = os.clock()
    if self.session.debugEnabled then
        local rs = {}
        for _, p in ipairs(Players:GetPlayers()) do
            if self.cfg.INCLUDE_LOCAL or p ~= localPlayer then
                rs[#rs+1] = fmt("uid=%d %s%s", p.UserId, p.Name,
                    p.Character and "" or " (no character yet)")
            end
        end
        self.session:debugLog("roster: " .. table.concat(rs, ", "))
    end
    notify("ROCORDER", "Recording -> " .. self.session.filename, 3)
    -- Surface the session's debug log to the global extractor worker so
    -- per-asset OK/FAILED lines land in this recording's .debug.log.
    _G.ROCORDER_CURRENT_DBG = self.session.debugEnabled
        and function(m) self.session:debugLog(m); self.session:flushDebug() end
        or nil
    self:_signalUI()
end

-- Gather every unique Roblox asset id referenced by a rig (meshes, textures,
-- color maps, decals, clothing) into `set`.
-- Collect every asset id a rig references into `set`. The optional `kinds`
-- table records id -> "mesh"|"image" so a downstream extractor knows which
-- Editable* API to call when going by-id (Stage 1 CDN-bypass in
-- _downloadAssets). meshId fields are meshes; everything else is an image.
local function collectAssetIds(rig, set, kinds)
    local function add(ref, kind)
        if type(ref) == "string" then
            local id = ref:match("(%d%d%d%d+)")
            if id then
                set[id] = true
                if kinds and not kinds[id] then kinds[id] = kind end
            end
        end
    end
    for _, p in ipairs(rig.parts) do
        add(p.meshId, "mesh"); add(p.textureId, "image"); add(p.colorMap, "image")
        add(p.normalMap, "image"); add(p.metalnessMap, "image")
        add(p.roughnessMap, "image")
        add(p.cageMeshId, "mesh"); add(p.wrapTargetCage, "mesh")
        add(p.referenceMeshId, "mesh")
        if p.decals then for _, d in ipairs(p.decals) do add(d.texture, "image") end end
    end
    if rig.clothing then
        add(rig.clothing.shirt, "image"); add(rig.clothing.pants, "image")
        add(rig.clothing.tshirt, "image")
    end
end

-- Download every asset the tracked characters use, into ROCORDER/assets/<id>,
-- using the executor's authenticated session. Runs in a coroutine so it never
-- blocks. Blender then reads these local files instead of hitting the (401'd)
-- anonymous CDN. `logSink` is the just-finished session (for its debug log).
-- Defer-mode IR drain (1.21.1). Take the rigData that's about to be written
-- alongside an IR clip and extract every asset it references RIGHT NOW —
-- synchronously, on the calling thread — by popping matching entries out of
-- the queue and processing them. Skips IDs already on disk or already
-- EXTRACTED by a prior drain.
--
-- Why synchronously: SaveReplay's pcall is the user's "save this moment"
-- action; the rig.json we're about to write references these assets. If we
-- left them in the queue and trusted the worker to catch up, the clip would
-- import with missing meshes (or fall through to HTTP which 401s for most
-- restricted UGC). The user accepts a small save-time delay in exchange for
-- zero in-game stutter — that's the whole point of Defer.
--
-- Bounded cost: only IDs referenced in the saved window get drained (typical
-- range: 20-80 assets for a 30s clip), at ~50 ms each via EditableMesh =
-- ~1-4 s of save delay. Leftover queue entries from outside the window
-- stay paused for the next drain.
function rec:_drainQueueForRigData(rigData)
    local Q = _G.ROCORDER_EXTRACT_QUEUE
    if not Q or not rigData or not rigData.players then return end

    -- Collect IDs from every revision (lives in lifeHistory + the live one).
    local needed = {}
    for _, p in pairs(rigData.players) do
        for _, rev in ipairs(p.revisions or {}) do
            collectAssetIds(rev, needed)  -- rev has parts+clothing, same shape
        end
    end

    local dbg = _G.ROCORDER_CURRENT_DBG
    local drained, alreadyDone, notQueued = 0, 0, 0
    for id in pairs(needed) do
        if EXTRACTED[id] or _isCached(id) then
            alreadyDone = alreadyDone + 1
        else
            local entry = Q.byId[id]
            if entry then
                Q.byId[id] = nil
                -- Pop the entry out of Q.queue (linear scan — N is at most a
                -- few hundred in practice and this runs once per IR save).
                for i, e in ipairs(Q.queue) do
                    if e == entry then
                        table.remove(Q.queue, i)
                        break
                    end
                end
                local ok, err = pcall(_processOne, entry, dbg)
                if not ok and dbg then
                    pcall(dbg, fmt("  IR drain: EXTRACT %s %s threw: %s",
                        entry.kind, entry.id, tostring(err)))
                end
                drained = drained + 1
                task.wait()  -- yield once per asset so the game keeps breathing
            else
                notQueued = notQueued + 1
            end
        end
    end

    if dbg then
        pcall(dbg, fmt("IR Defer drain: %d extracted, %d already cached, "
            .. "%d not in queue (will use HTTP fallback)",
            drained, alreadyDone, notQueued))
    end
end

function rec:_downloadAssets(logSink)
    if not self.cfg.DOWNLOAD_ASSETS then return end
    -- Concurrency guard: prevent the dual-download bug where a re-loaded
    -- recorder's reload-guard Stop() races the user's F8 Stop() and both
    -- kick off this function in parallel (you'd see every asset downloaded
    -- twice in the log and "ASSET DOWNLOAD start/done" appearing twice).
    if _G.ROCORDER_ASSETS_RUNNING then
        if logSink and logSink.debugEnabled then
            logSink:debugLog("ASSET DOWNLOAD already running — skipping duplicate call")
            logSink:flushDebug()
        end
        return
    end
    _G.ROCORDER_ASSETS_RUNNING = true

    local ids = {}
    local kinds = {}   -- id -> "mesh"|"image" for the by-id Editable* step
    for _, e in pairs(self.tracker.tracked) do collectAssetIds(e.rig, ids, kinds) end
    local list = {}
    for id in pairs(ids) do list[#list + 1] = id end
    if #list == 0 then return end

    local function dbg(msg)
        if logSink and logSink.debugEnabled then
            logSink:debugLog(msg); logSink:flushDebug()
        end
    end

    -- Reject error-page bodies. game:HttpGet (and some request impls) return
    -- the 401/403 error TEXT as a normal string for non-2xx responses; saving
    -- that as the asset file produced "meshes" that silently fell back to a box
    -- on import. We reject JSON/HTML/known error-page bodies via the
    -- module-scope `looksLikeAsset` helper hoisted near _processOne.

    task.spawn(function()
        if not isfolder(ASSETS_FOLDER) then pcall(makefolder, ASSETS_FOLDER) end
        local okc, failc, skipc = 0, 0, 0
        local missing = {}  -- ids that couldn't be fetched anywhere
        dbg(fmt("ASSET DOWNLOAD start: %d unique assets — readers: "
            .. "EditableMesh/Image=%s httpRequest=%s getcustomasset=%s "
            .. "getsynasset=%s readcustomasset=%s readasset=%s getAssetBytes=%s",
            #list,
            EXTRACT_OK and "yes" or "no",
            httpRequest and "yes" or "no",
            getCustomAsset and "yes" or "no",
            getSynAsset and "yes" or "no",
            readCustomAsset and "yes" or "no",
            readAsset and "yes" or "no",
            getAssetBytes and "yes" or "no"))
        notify("ROCORDER", fmt("Downloading %d assets…", #list), 3)

        for _, id in ipairs(list) do
            local path = ASSETS_FOLDER .. "/" .. id

            -- Treat as cached if the queue worker already extracted/saved it
            -- this session (EXTRACTED flag — survives the brief writefile→
            -- isfile lag) OR if any form is on disk. For bare bin files we
            -- still validate via looksLikeAsset to weed out 401 error-page
            -- bodies left by pre-1.7.2 versions.
            local cached = false
            if EXTRACTED[id] then
                cached = true
            elseif isfile and (isfile(_geomPath(id)) or isfile(_imgPath(id))) then
                cached = true
            elseif isfile and isfile(path) then
                if readfile then
                    local okr, existing = pcall(readfile, path)
                    if okr and looksLikeAsset(existing) then
                        cached = true
                    elseif delfile then
                        pcall(delfile, path)  -- stale 401 body; replace it
                    end
                else
                    cached = true  -- can't validate; trust it
                end
            end

            if cached then
                skipc += 1
            else
                local body, source
                local handled = false

                -- 0) Editable* BY ASSET ID (Stage 1) — read the engine's loaded
                --    copy directly, bypassing CDN auth. Same method the
                --    in-recording worker uses; the post-Stop phase used to skip
                --    it and jump straight to getcustomasset + HTTP, which 401 on
                --    off-sale UGC (that's how departed players' heads/accessories
                --    were lost). CreateEditable*Async reads by id, so as long as
                --    the asset is still in the client's content cache this
                --    succeeds with no live instance needed.
                if EXTRACT_OK and not EXTRACTED[id] then
                    local ebody, epath
                    if kinds[id] == "mesh" then
                        local geom = extractMeshFromPart(nil,
                            { meshId = "rbxassetid://" .. id })
                        if geom then
                            local enc = _encodeGeomChunked(geom)
                            if enc then ebody, epath = enc, _geomPath(id) end
                        end
                    else
                        ebody = extractImageFromContent("rbxassetid://" .. id)
                        if ebody then epath = _imgPath(id) end
                    end
                    if ebody and epath and pcall(writefile, epath, ebody) then
                        EXTRACTED[id] = true
                        okc += 1
                        dbg(fmt("  asset %s via EditableMesh/Image by-id "
                            .. "(CDN bypass) OK (%d bytes)", id, #ebody))
                        handled = true
                    end
                end

                if not handled then
                -- 1) ContentProvider/getcustomasset: the client already has this
                --    asset loaded — pull bytes straight from the in-memory copy.
                --    Works for any asset the player can currently see in-game,
                --    including UGC the CDN refuses to serve us anonymously.
                local cp, cpSrc = readFromContentProvider(id, dbg)
                if cp and #cp > 0 then body, source = cp, cpSrc end

                -- 2) Authenticated HTTP with proper game-client headers.
                if not body and httpRequest then
                    local urls = {
                        "https://assetdelivery.roblox.com/v1/asset/?id=" .. id,
                        "https://assetdelivery.roblox.com/v2/asset/?id=" .. id,
                        "https://c0.rbxcdn.com/" .. id,
                        "https://t0.rbxcdn.com/" .. id,
                    }
                    for _, url in ipairs(urls) do
                        local okr, resp = pcall(httpRequest, {
                            Url = url, Method = "GET",
                            Headers = {
                                ["User-Agent"]      = "Roblox/WinInet",
                                ["Roblox-Place-Id"] = tostring(game.PlaceId),
                                ["Accept"]          = "*/*",
                            },
                        })
                        if okr and type(resp) == "table" then
                            local code = resp.StatusCode or resp.Status or 200
                            if resp.Body and #resp.Body > 0 and code >= 200 and code < 300 then
                                body, source = resp.Body, url:match("//([^/]+)")
                                break
                            else
                                dbg(fmt("  asset %s %s -> %s",
                                    id, url:match("//([^/]+)"), tostring(code)))
                            end
                        end
                    end
                end

                -- 3) Last resort: plain game:HttpGet on the v1 endpoint.
                if not body then
                    local url = "https://assetdelivery.roblox.com/v1/asset/?id=" .. id
                    local okg, b = pcall(function() return game:HttpGet(url, true) end)
                    if okg and type(b) == "string" and #b > 0 and b:sub(1, 3) ~= "404" then
                        body, source = b, "HttpGet"
                    end
                end

                if body and looksLikeAsset(body) then
                    local okw = pcall(writefile, path, body)
                    if okw then
                        okc += 1
                        dbg(fmt("  asset %s via %s (%d bytes) OK",
                            id, tostring(source), #body))
                    else
                        failc += 1
                    end
                else
                    -- don't save an error page as if it were the asset
                    if body then
                        dbg(fmt("  asset %s rejected via %s (not a mesh/image, "
                            .. "%d bytes — likely 401/403 body)",
                            id, tostring(source), #body))
                    else
                        dbg(fmt("  asset %s — all download paths failed", id))
                    end
                    failc += 1
                    missing[#missing + 1] = id
                end
                end   -- if not handled
            end
            task.wait()  -- yield between downloads so we never hitch the client
        end

        dbg(fmt("ASSET DOWNLOAD done: %d saved, %d already cached, %d failed -> %s",
            okc, skipc, failc, ASSETS_FOLDER))
        -- Write a human-readable list of unfetchable assets next to the cache
        -- so the user can hand-drop them (drag any equivalent .mesh / .png /
        -- .jpg into ROCORDER/assets named '<id>' and the importer will pick
        -- it up automatically).
        if #missing > 0 then
            local lines = {
                "# Assets the executor couldn't fetch (CDN refused, asset has",
                "# restricted permissions, or the in-memory copy wasn't reachable).",
                "# Drop a file named EXACTLY '<id>' into ROCORDER/assets/ — the",
                "# importer's local-first lookup will use it.",
                "",
            }
            for _, id in ipairs(missing) do lines[#lines + 1] = id end
            pcall(writefile, ASSETS_FOLDER .. "/_missing.txt",
                table.concat(lines, "\n") .. "\n")
        end
        notify("ROCORDER",
            fmt("Assets: %d saved, %d cached, %d failed%s", okc, skipc, failc,
                #missing > 0 and "\nSee ROCORDER/assets/_missing.txt" or ""), 6)
        _G.ROCORDER_ASSETS_RUNNING = nil
    end)
end

function rec:Stop()
    if not self.session then return end
    local s = self.session
    self.session = nil
    -- Final in-band records BEFORE the last flush, so the .rec is
    -- self-sufficient: anything that reads only the .rec gets the same health
    -- and completion story the meta sidecar tells.
    local finalT = s:elapsed()
    self.tracker:drainDeclarations(s:recordSink())
    s:writeHealth(finalT)
    s:writeRecord("M", s:buildMeta(true))
    s:flush()
    -- only include players actually seen during THIS recording (the tracker
    -- persists across sessions for Instant Replay)
    local data, nPlayers = self.tracker:rigData(s.filename, s.startClock)
    s:writeRig(data)
    s:writeMeta(true)
    self:_invalidateRecordingsCache()
    if s.debugEnabled then
        s:debugLog(fmt("STOP after %.2fs: frames=%d slots=%d pad=%d "
            .. "achieved=%.4fHz declared=%dHz stalls=%d gaps=%d flushFail=%d "
            .. "rigPlayers=%d",
            finalT, s.tickCount, s.slotCount, s.padSlots,
            finalT > 0 and (s.tickCount / finalT) or 0, s.cfg.TICK_RATE,
            s.stallCount, s.gapCount, s.flushFailures, nPlayers))
        s:debugLog(fmt("STOP tick skew (G15): n=%d mean=%.4fs max=%.4fs "
            .. "hist(<5,<10,<20,<40,<80,<160,<320,<640,<1280,>=1280 ms)=%s",
            s.skewN, s.skewN > 0 and (s.skewSum / s.skewN) or 0, s.skewMax,
            table.concat(s.skewHist, "/")))
        for uid, e in pairs(self.tracker.tracked) do
            if e.lastSeenClock and e.lastSeenClock >= s.startClock then
                s:debugLog(fmt("  uid=%d (%s) kind=%s ticks=%d culled=%d "
                    .. "parts=%d joints=%d scope(in/out)=%d/%d",
                    uid, e.rig.name,
                    e.subjectKind or (e.isViewmodel and "viewmodel" or "player"),
                    e.ticks, e.culledTicks, #e.rig.parts, #e.rig.joints,
                    e.scopeEnters or 0, e.scopeExits or 0))
            end
        end
        -- [2.3.0/DISCOVER] + [2.3.0/STREAM] final report. REPORTED, not
        -- silently absorbed: the whole point of the reconciliation is that a
        -- recording which saw fewer rigs than the world holds says so.
        local tr = self.tracker
        local ss = tr.scanStats
        s:debugLog(fmt("STOP discovery: scans=%d lastScanMs=%.1f "
            .. "subjectsTracked=%d overCapTicks=%d originBlindTicks=%d",
            tr.scanCount or 0, tr.scanMs or 0, tr.subjectsSeen or 0,
            tr.subjectsCapped or 0, tr.originUnreadableTicks or 0))
        if ss then
            s:debugLog(fmt("STOP subjects: humanoids=%d nonPlayer=%d "
                .. "rigsResolved=%d rigsEmpty=%d rigsOversize=%d "
                .. "rigsUNRESOLVED=%d reconcile=%s",
                ss.humanoids or 0, ss.humanoidsNonPlayer or 0,
                ss.rigsResolved or 0, ss.rigsEmpty or 0, ss.rigsOversize or 0,
                ss.rigsUnresolved or 0, tostring(ss.rigsReconcile)))
            if (ss.rigsUnresolved or 0) > 0 then
                s:debugLog(fmt("*** %d rig(s) COULD NOT BE RESOLVED. This "
                    .. "recording contains fewer rigs than the world reports. "
                    .. "StreamingEnabled=%s. This is not silent: it is here, "
                    .. "in .meta.json streaming.rigsUnresolved, and in #H.",
                    ss.rigsUnresolved,
                    tostring((_streamingReport(nil) or {}).enabled)))
            end
            if (ss.oversize or 0) > 0 then
                s:debugLog(fmt("*** %d subject(s) REFUSED for exceeding "
                    .. "MAX_SUBJECT_PARTS=%d; largest was %d parts at %s",
                    ss.oversize, s.cfg.MAX_SUBJECT_PARTS or 0,
                    ss.oversizeMaxParts or 0, tostring(ss.oversizeWorst)))
            end
            if ss.rigsReconcile == false then
                s:debugLog("*** RIG RECONCILIATION FAILED: the buckets do not "
                    .. "add up to the non-player Humanoid count. The subject "
                    .. "counts in this file are a LOWER BOUND — say so.")
            end
        else
            s:debugLog("STOP subjects: no discovery pass completed "
                .. "(SRC_SUBJECTS off, or the recording was shorter than one "
                .. "DISCOVER_INTERVAL). NOT the same as 'found nothing'.")
        end
        s:flushDebug()
    end
    -- The toast now states the ACHIEVED rate next to the requested one. A
    -- session that delivered 19 Hz against a 30 Hz request can no longer look
    -- like a clean 30 Hz session anywhere in the product.
    notify("ROCORDER", fmt("Saved %d frames @ %.1f Hz (asked %d Hz) -> %s",
        s.tickCount, finalT > 0 and (s.tickCount / finalT) or 0,
        s.cfg.TICK_RATE, s.filename), 4)
    _G.ROCORDER_CURRENT_DBG = nil
    self:_downloadAssets(s)
    self:_signalUI()
end

function rec:Toggle() if self.session then self:Stop() else self:Start() end end
function rec:IsRecording() return self.session ~= nil end

function rec:SaveReplay(seconds)
    if not self.cfg.IR_ENABLED or not self.replay then
        notify("ROCORDER", "Instant Replay is off — enable it in Settings.", 4)
        return nil, "IR off"
    end
    if self.replay.count == 0 then
        notify("ROCORDER", "Replay buffer is empty.", 3)
        return nil, "empty"
    end
    -- Take the save lock: blocks the IR eviction scanner from deleting any
    -- asset for the duration of this save. Cleared in finally-style at exit.
    _G.ROCORDER_SAVE_IN_PROGRESS = true
    local ok, saved, frames, secsOut = pcall(function()
        seconds = seconds or self.cfg.IR_BUFFER_SEC
        -- only players seen within the buffered window
        local rigData = self.tracker:rigData("",
            os.clock() - (self.cfg.IR_BUFFER_SEC + 2))
        -- Defer mode: the queue worker has been paused since IR started,
        -- so the assets this clip references aren't on disk yet. Drain
        -- ONLY the IDs this saved window references, synchronously,
        -- before writing the rig.json (so importer-side lookups land).
        -- Quiet/Live had the worker running and may have finished most;
        -- they fall through to the existing post-save _downloadAssets.
        if (self.cfg.EXTRACT_MODE or "Quiet") == "Defer" then
            self:_drainQueueForRigData(rigData)
        end
        return self.replay:save(FOLDER, self.cfg, rigData, seconds)
    end)
    _G.ROCORDER_SAVE_IN_PROGRESS = false
    if not ok then
        notify("ROCORDER", "Replay save threw: " .. tostring(saved), 5)
        return nil, saved
    end
    if not saved then
        notify("ROCORDER", "Replay save failed: " .. tostring(frames), 5)
        return nil, frames
    end
    notify("ROCORDER",
        fmt("Saved %.1fs clip (%d frames) -> %s", secsOut, frames, saved), 5)
    self:_invalidateRecordingsCache()
    self:_downloadAssets(nil)
    self:_signalUI()
    return saved
end

-- name -> { size, meta?, header?, mtime? }
rec._recordingsCache = {}

function rec:_invalidateRecordingsCache(name)
    if name then self._recordingsCache[name] = nil
    else self._recordingsCache = {} end
end

local function _readJSONFile(path)
    if not (readfile and isfile and isfile(path)) then return nil end
    local ok, body = pcall(readfile, path)
    if not ok or type(body) ~= "string" then return nil end
    local ok2, data = pcall(function() return HttpService:JSONDecode(body) end)
    if ok2 then return data end
    return nil
end

local function _readHeaderFromRec(path)
    if not readfile then return nil end
    local ok, body = pcall(readfile, path)
    if not ok or type(body) ~= "string" then return nil, 0 end
    local firstLine = body:match("^([^\n]+)")
    if not firstLine then return nil, #body end
    local ok2, data = pcall(function() return HttpService:JSONDecode(firstLine) end)
    return ok2 and data or nil, #body
end

function rec:GetRecordings()
    if not listfiles then return {} end
    local out = {}

    -- Build info row for one .rec file at any layout. `dir` is the folder
    -- the .rec lives in (FOLDER for old flat layout, ROCORDER/recordings/
    -- <base> for new subfolder layout).
    local function processRecPath(path, dir)
        local norm = path:gsub("\\", "/")
        local name = norm:match("([^/]+)$") or norm
        if name:sub(-4) ~= ".rec" then return end
        local base = name:gsub("%.rec$", "")
        local metaPath = dir .. "/" .. base .. ".meta.json"

        -- prefer the small meta sidecar for almost everything; only fall
        -- back to scanning the (potentially huge) .rec header when the
        -- meta file is missing (in-progress recording or pre-1.2 file).
        local meta = _readJSONFile(metaPath)
        local size = meta and meta.byteCount or 0
        local header = nil
        if not meta then
            local h, sz = _readHeaderFromRec(path)
            header = h
            size = sz
        end

        local info = {
            name        = name,
            base        = base,
            path        = path,
            folder      = dir,        -- 1.24.0: for "Show in folder" + per-rec clear
            size        = size,
            startedAt   = (meta and meta.startedAt) or (header and header.startedAt),
            durationSec = meta and meta.durationSec or nil,
            frameCount  = meta and meta.frameCount  or nil,
            placeId     = (meta and meta.placeId)   or (header and header.placeId),
            placeName   = (meta and meta.placeName) or (header and header.placeName),
            sources     = (meta and meta.sources)   or (header and header.sources),
            isClip      = (header and header.source == "instant-replay")
                        or (meta and meta.source == "instant-replay") or false,
            hasMeta     = meta ~= nil,
            -- 2.0.0 / fix 4: a recording that was interrupted is now VISIBLE
            -- here instead of listing as an ordinary one and dying at import.
            -- The meta sidecar exists from Start, so `complete == false` means
            -- "Stop never ran"; `hasRig == false` means the part tables are
            -- only in the .rec and rec_recover.py must rebuild them.
            recFormat   = (meta and meta.recFormat) or (header and header.format),
            achievedHz  = meta and meta.achievedHz or nil,
            padSlots    = meta and meta.padSlots   or nil,
            hasRig      = (isfile and isfile(dir .. "/" .. base .. ".rig.json")) and true or false,
            complete    = meta and (meta.complete == true) or false,
        }
        -- v3 recordings have no `complete` field at all. Do not report them as
        -- incomplete: they predate the flag. `null` means "not read".
        if meta and meta.complete == nil then info.complete = nil end
        if not info.placeName and info.placeId then
            info.placeName = lookupGameName(info.placeId)
        end
        out[#out + 1] = info
    end

    -- Old flat layout: ROCORDER/replay_<placeId>_<unix>.rec + sister files.
    -- We keep reading these so pre-1.24 recordings stay listed and deletable.
    local ok, files = pcall(listfiles, FOLDER)
    if ok and type(files) == "table" then
        for _, path in ipairs(files) do processRecPath(path, FOLDER) end
    end

    -- New subfolder layout: ROCORDER/recordings/<base>/<base>.rec etc.
    -- One folder per recording. We list children of the recordings root,
    -- then list each child folder's contents.
    if isfolder and isfolder(RECORDINGS_FOLDER) then
        local ok2, subs = pcall(listfiles, RECORDINGS_FOLDER)
        if ok2 and type(subs) == "table" then
            for _, subPath in ipairs(subs) do
                local subNorm = subPath:gsub("\\", "/")
                local ok3, inner = pcall(listfiles, subPath)
                if ok3 and type(inner) == "table" then
                    for _, p in ipairs(inner) do processRecPath(p, subNorm) end
                end
            end
        end
    end

    -- Default sort: newest first. The Files tab re-sorts by other keys on
    -- demand; new naming sorts chronologically as a lexical side-effect,
    -- and old `replay_<placeId>_<unix>` sorts by recency too (the unix
    -- suffix is monotonic).
    table.sort(out, function(a, b) return a.name > b.name end)
    return out
end

function rec:DeleteRecording(name)
    if not delfile then return false, "executor lacks delfile" end
    local base = name:gsub("%.rec$", "")

    -- New layout: delete the per-recording subfolder's 4 files (and the
    -- folder itself if the executor exposes delfolder).
    local recFolder = recordingFolderPath(base)
    if isfolder and isfolder(recFolder) then
        pcall(delfile, recFolder .. "/" .. base .. ".rec")
        pcall(delfile, recFolder .. "/" .. base .. ".rig.json")
        pcall(delfile, recFolder .. "/" .. base .. ".debug.log")
        pcall(delfile, recFolder .. "/" .. base .. ".meta.json")
        -- Try to remove the now-empty folder so the Files tab doesn't show a
        -- ghost entry. delfolder is not universal (older executors lack it);
        -- the pcall just swallows the error if it's missing.
        pcall(function() (delfolder or rmfolder)(recFolder) end)
    end

    -- Old flat layout fallback — harmless if the files don't exist there.
    pcall(delfile, FOLDER .. "/" .. base .. ".rec")
    pcall(delfile, FOLDER .. "/" .. base .. ".rig.json")
    pcall(delfile, FOLDER .. "/" .. base .. ".debug.log")
    pcall(delfile, FOLDER .. "/" .. base .. ".meta.json")
    self:_invalidateRecordingsCache(name)
    return true
end

-- Collect every asset id referenced by a single recording's rig.json.
-- Returns a set ({[id] = true}). Empty if the rig is unreadable.
function rec:_recordingAssetIds(rec_info)
    local ids = {}
    if not rec_info then return ids end
    local rigPath = (rec_info.folder or FOLDER) .. "/"
        .. (rec_info.base or rec_info.name:gsub("%.rec$", "")) .. ".rig.json"
    local rig = _readJSONFile(rigPath)
    if not rig or not rig.players then return ids end
    for _, p in pairs(rig.players) do
        local revs = p.revisions
        if revs then
            for _, rev in ipairs(revs) do collectAssetIds(rev, ids) end
        else
            collectAssetIds(p, ids)
        end
    end
    return ids
end

-- Build a map of [asset id] -> reference count across `allFiles` (typically
-- the output of rec:GetRecordings). Used by the Files tab to compute, for
-- each row, the assets that ONLY that recording references — and that are
-- therefore safe to clear without breaking another recording's import.
function rec:_buildAssetRefCount(allFiles)
    local count = {}
    for _, f in ipairs(allFiles or {}) do
        for id in pairs(self:_recordingAssetIds(f)) do
            count[id] = (count[id] or 0) + 1
        end
    end
    return count
end

-- Asset ids that this recording references AND no other recording does.
-- Caller passes a precomputed refCount map (from _buildAssetRefCount) so
-- N rows = 1 disk pass instead of N². When `mustBeCached` is true (the
-- default for the Files-tab Clear button) we additionally require the id
-- to currently exist in the on-disk cache — otherwise the button label
-- would still say "Clear 19 unique" right after a successful Clear, when
-- the unique ids still uniquely belong to the recording but the files
-- they point to are gone. Returns {set, count}.
function rec:UniqueAssetsFor(rec_info, refCount, mustBeCached)
    if mustBeCached == nil then mustBeCached = true end
    local mine = self:_recordingAssetIds(rec_info)
    local unique, n = {}, 0
    local skipShared, skipNotCached = 0, 0
    for id in pairs(mine) do
        local rc = refCount[id] or 0
        if rc > 1 then
            skipShared = skipShared + 1
        elseif mustBeCached and not _isCached(id) then
            skipNotCached = skipNotCached + 1
        else
            unique[id] = true; n = n + 1
        end
    end
    print(fmt("[ROCORDER unique] rec=%s: %d in rig, %d shared (skipped), "
        .. "%d not-cached (skipped, mustBeCached=%s), %d truly unique",
        (rec_info and rec_info.base) or "?",
        (function() local c = 0; for _ in pairs(mine) do c = c + 1 end; return c end)(),
        skipShared, skipNotCached, tostring(mustBeCached), n))
    return unique, n
end

-- Clear cached assets.
--   ClearAssets()          — wipe ROCORDER/assets/ entirely (global cache)
--   ClearAssets(id_set)    — wipe only the listed ids (and their .geom.json
--                            / .png companions). Caller is responsible for
--                            providing a "safe" set — typically just the
--                            ids unique to one recording (UniqueAssetsFor).
-- Both modes reset the in-memory EXTRACTED dedup set for the cleared ids so
-- they'll be re-extracted on the next recording / import. Returns the
-- number of files deleted, or 0 on failure.
function rec:ClearAssets(idSet)
    if not delfile or not listfiles or not isfolder then return 0 end
    if not isfolder(ASSETS_FOLDER) then return 0 end

    if idSet then
        local n = 0
        local idCount = 0
        local missing = 0
        for id in pairs(idSet) do
            idCount = idCount + 1
            local deletedAny = false
            -- _isCached probes <id>.geom.json (meshes), <id>.rgba (images,
            -- the actual on-disk format), <id> (bare bin). PNG was a guess
            -- from 1.24.x — the image extractor writes .rgba, so the
            -- previous extension list (.png) silently left every image
            -- cached after a Clear, which kept _isCached returning true
            -- and the button label stuck at "Clear N unique".
            for _, ext in ipairs({ "", ".geom.json", ".rgba" }) do
                local p = ASSETS_FOLDER .. "/" .. id .. ext
                if isfile and isfile(p) then
                    if pcall(delfile, p) then
                        n = n + 1; deletedAny = true
                        print(fmt("[ROCORDER clear] deleted %s", p))
                    end
                end
            end
            if not deletedAny then
                missing = missing + 1
                print(fmt("[ROCORDER clear] id %s — no files on disk", id))
            end
            EXTRACTED[id] = nil
        end
        print(fmt("[ROCORDER clear] summary: %d ids requested, %d files "
            .. "deleted, %d ids had no on-disk files", idCount, n, missing))
        return n
    end

    -- Global wipe: every file under ROCORDER/assets/. Reset the in-memory
    -- dedup set entirely.
    local ok, files = pcall(listfiles, ASSETS_FOLDER)
    if not ok or type(files) ~= "table" then return 0 end
    local n = 0
    for _, p in ipairs(files) do
        if pcall(delfile, p) then n = n + 1 end
    end
    for k in pairs(EXTRACTED) do EXTRACTED[k] = nil end
    return n
end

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
    -- live-apply effects
    if key == "POS_PRECISION" or key == "ROT_PRECISION" then self:_rebuildEncoder() end
    if key == "TICK_RATE" then self:_setActive() end
    if key == "TICK_RATE" or key == "IR_BUFFER_SEC" then self:_ensureReplay() end
    if key == "IR_ENABLED" then
        if value then self:_ensureReplay()
        elseif self.replay then self.replay:clear() end
    end
    if key == "IR_ENABLED" or key == "INDICATOR_ENABLED" or key == "INDICATOR_CORNER" then
        if Indicator then Indicator:refresh() end
    end
    self:_signalUI()
    return true
end

----------------------------------------------------------------
-- Heartbeat loop
----------------------------------------------------------------
rec:_rebuildEncoder()
rec:_ensureReplay()
rec:_setActive()

rec.conns.heartbeat = RunService.Heartbeat:Connect(function()
    local now = os.clock()
    local cfg = rec.cfg
    local s   = rec.session

    -- stall detection (only meaningful while a session writes a debug log)
    if s and s.debugEnabled then
        local gap = now - rec.lastHeartbeat
        if rec.lastHeartbeat > 0 and gap > 0.15 then
            s.stallCount += 1
            s:debugLog(fmt("heartbeat stall %.2fs", gap))
        end
    end
    rec.lastHeartbeat = now

    local active = s or cfg.IR_ENABLED
    if not active then
        rec.nextTickAt = now  -- don't accumulate catchup while idle
        -- [2.5.2/DEBUGVIEW] Nothing is tracked while idle, so nothing may be
        -- labelled as if it were. `shown` gates it so the idle path stays two
        -- table reads.
        if rec.debugView and rec.debugView.shown then
            pcall(rec.debugView.hide, rec.debugView)
        end
        return
    end

    if now >= rec.nextTickAt then
        local debugLog = s and s.debugEnabled and function(m) s:debugLog(m) end or nil

        -- ============================================================
        -- G15 — ONE CLOCK.
        -- v3 stamped a frame with `rec.nextTickAt - startClock` (the SCHEDULED
        -- slot time) while every lifetime, every partSpan and every life
        -- boundary used `now - startClock` (the ACTUAL heartbeat time), across
        -- 8 call sites. Under catchup those diverge by however late the client
        -- was — bounded only by MAX_CATCHUP_SEC = 5 s — and the divergence is
        -- largest exactly when the client is struggling.
        -- Both are now `sampleT`. `skew` is the quantity that used to hide the
        -- difference, and it is now MEASURED on every tick.
        -- ============================================================
        local scheduled = rec.nextTickAt
        local skew      = now - scheduled
        local sampleT   = s and (now - s.startClock) or (now - rec.scriptStart)

        -- [2.3.0/DISCOVER] Kick the world walk if it is due. This only SPAWNS
        -- the coroutine; the walk yields every 2,000 instances and its result
        -- is applied on a later tick inside Tracker:snapshot, so a full
        -- workspace scan can never land inside a sample.
        rec.tracker.currentT = sampleT
        rec.tracker:discoverTick(cfg, rec.encode, debugLog)

        -- assemble snapshot from each enabled source
        local snapshot = {}
        -- 2.3.0: subjects and the viewmodel are their own sources. Before this,
        -- turning "Player parts" off silently turned the viewmodel off too,
        -- because Tracker:snapshot — which owns all three — was only reached
        -- through that one flag.
        if cfg.SRC_PLAYER_PARTS or cfg.SRC_SUBJECTS ~= false
           or cfg.CAPTURE_VIEWMODEL ~= false then
            local rows = rec.tracker:snapshot(cfg, rec.encode, debugLog)
            for i = 1, #rows do snapshot[#snapshot + 1] = rows[i] end
        end
        if cfg.SRC_CAMERA then
            local camStr = captureCameraStr(rec.encode, cfg.POS_PRECISION)
            if camStr then
                snapshot[#snapshot + 1] = { cam = camStr }
                -- [2.5.3/CAMTICK] Stamped HERE, on the one line that actually
                -- appends a camera column, and nowhere else -- the same
                -- discipline as `entry.lastSeenClock`. Before this the panel
                -- inferred the camera was emitting from "a session exists",
                -- which reports the SETTING and not the WRITE:
                -- `captureCameraStr` returns nil when
                -- `workspace.CurrentCamera` is nil and the frame gets no
                -- chunk, and the readout said "emitting" straight through it.
                rec.tracker.camLastClock = os.clock()
                rec.tracker.camTicks = (rec.tracker.camTicks or 0) + 1
            end
        end

        -- ============================================================
        -- G2 — ONE FRAME PER REAL SAMPLE.
        -- v3's catchup loop wrote the SAME snapshot into EVERY tick slot that
        -- had come due. On the Rivals session that made 36.028% of the frames
        -- byte-identical duplicates (311,831,772 B, 36.10% of the file) and
        -- turned a declared 30 Hz into 19.1925 Hz of distinct samples.
        --
        -- What 30 Hz MEANS in /4: a sampling CEILING, not a delivery promise.
        -- A Heartbeat handler cannot produce a second sample inside one
        -- rendered frame, so "fresh snapshot per tick" is not achievable at
        -- all below TICK_RATE fps — the only real choice was pad or don't pad.
        -- /4 does not pad. It advances the ladder, counts the slots skipped,
        -- and writes ONE frame carrying `*<slots>`, so a consumer that wants
        -- v3's fixed 30 Hz grid can reconstruct it EXACTLY and one that wants
        -- real samples just reads them.
        -- ============================================================
        local maxCatchup = math.ceil(cfg.MAX_CATCHUP_SEC / rec.tickInterval)
        local slots = 0
        while now >= rec.nextTickAt and slots < maxCatchup do
            rec.nextTickAt = rec.nextTickAt + rec.tickInterval
            slots += 1
        end
        if slots < 1 then slots = 1 end

        if s then
            s:noteSkew(skew)
            if cfg.LOG_TICK_SKEW then
                s:debugLog(fmt("tick t=%.4f slot=%.4f skew=%+.4f slots=%d",
                    sampleT, scheduled - s.startClock, skew, slots))
            end
            -- Declarations FIRST: a slot must exist in the stream before any
            -- frame line references it.
            rec.tracker:drainDeclarations(s:recordSink())
            s:writeFrame(sampleT, snapshot, slots)
            if now - s.healthAt >= (cfg.HEALTH_INTERVAL or 5.0) then
                s.healthAt = now
                s:writeHealth(sampleT)
                -- Rewrite the (still complete=false) meta sidecar so the Files
                -- tab shows a live recording's real size / rate, and so a crash
                -- leaves a meta that is at most HEALTH_INTERVAL seconds stale
                -- instead of no meta at all. ~1 KB per write.
                s:writeMeta(false)
            end
        end
        if cfg.IR_ENABLED and rec.replay then
            rec.replay:push(now - rec.scriptStart, snapshot, slots)
        end

        if now >= rec.nextTickAt then
            local lost = now + rec.tickInterval - rec.nextTickAt
            if s then
                s.gapCount += 1
                s:debugLog(fmt(
                    "*** GAP CREATED: catchup cap hit (one sample stood for %d "
                 .. "slots), jumped %.2fs forward (≈%d slots dropped entirely)",
                    slots, lost, math.floor(lost * cfg.TICK_RATE + 0.5)))
            end
            rec.nextTickAt = now + rec.tickInterval
        end
    end

    -- [2.5.2/DEBUGVIEW]  The live in-world view. AFTER the sample, so it reads
    -- the Tracker state this frame actually produced, and behind a pcall so a
    -- fault in a DEBUG READOUT can never take down a recording in progress --
    -- the readout is the disposable half of that pair. With the setting off
    -- the whole thing is two table reads and a branch: no pcall, no closure,
    -- no allocation, and the BillboardGuis do not exist.
    local dv = rec.debugView
    if cfg.DEBUG_VIEW and dv then
        pcall(dv.tick, dv, cfg, now, true)
    elseif dv and dv.shown then
        pcall(dv.hide, dv)
    end

    if s and now - rec.lastFlushAt >= cfg.FLUSH_INTERVAL then
        s:flush(); s:flushDebug()
        rec.lastFlushAt = now
    end
end)

----------------------------------------------------------------
-- UI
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
-- [2.5.2/DEBUGVIEW]  LIVE IN-WORLD CAPTURE VIEW
--
-- "could you make objects that are being currently recorded display their
-- status in 3d space? so i see live what is being recorded." Until now the
-- Record tab showed ONE number -- "Players tracked" -- and since 2.2.0 added
-- the discovery layer that number does not describe most of what is captured.
--
-- FOUR RULES THIS THING IS BUILT UNDER, each one a defect already paid for:
--
--  1. IT READS, IT DOES NOT MEASURE. Every value comes from
--     `Tracker:debugRows`, which reads the entry fields the radius rule
--     itself wrote. Nothing here recomputes a distance or re-evaluates a
--     verdict. See the block on `debugRows` for field-by-field provenance.
--  2. IT COSTS NOTHING WHILE OFF. The Heartbeat hook is
--     `if cfg.DEBUG_VIEW and dv` -- two table reads and a branch. No pcall,
--     no closure, no allocation, and the BillboardGuis are never created
--     until the setting is turned on once.
--  3. IT POOLS AND IT DIFFS. Billboards are created once, up to
--     DEBUG_VIEW_MAX, and thereafter only re-pointed (`Adornee`) and
--     re-labelled. Every write is guarded by a comparison against the value
--     last written to that exact property, so a subject standing still costs
--     comparisons and ZERO property writes. The timeline work measured a GUI
--     element write at roughly 1.6 us plus about as much again in the 2D
--     layout pass, and measured pooling beating rebuilding by a wide margin
--     in three independent implementations -- so a rebuild-per-frame design
--     was refused before it was written rather than after it was measured.
--  4. IT SAYS WHEN IT IS CAPPED. The banner states drawn-vs-tracked on every
--     update and turns red when the cap is biting. A view that silently drew
--     the first N of M would be a worse lie than no view at all.
--
-- IT ALSO MEASURES ITSELF. `update` is timed on every call and the rolling
-- mean and worst case go into the banner, in the game, at the subject count
-- the user actually has -- because an offline harness can only measure the
-- property-write half of the cost, never the render half.
--
-- WHAT IT DELIBERATELY DOES NOT DO: it does not parent anything into the
-- world. Every BillboardGui lives in one Folder under `getUIParent()` and
-- reaches its subject through `Adornee`. Inserting GUI instances into the
-- characters and vehicles being recorded would mutate the world during a
-- capture, and the recorder's own `_appendNewParts` and discovery walk would
-- then be walking instances the debug view created.
--
-- IT LIVES ON `rec` rather than in a file-scope local, and that is MEASURED,
-- not stylistic: Luau allows 200 locals per function, this file is one
-- function, and it was at 199. See Tracker.radiusBounds.
----------------------------------------------------------------
rec.debugView = {
    folder  = nil,
    banner  = nil,
    pool    = {},          -- [i] = { bb, bg, stroke, title, detail, cached... }
    shown   = false,
    nextAt  = 0,
    updates = 0, sumMs = 0, maxMs = 0, lastMs = 0,
    W = 236, H = 36,       -- label size in pixels

    -- The colour key. The three that are not obvious ARE the feature:
    --   band     in the dead band AND still recording -- the state a user has
    --            no other way to perceive.
    --   pending  inside the ENTER radius and NOT recording. Should last one
    --            frame. If it is readable, admission is not happening per
    --            frame.
    --   over     past the LEAVE radius and STILL recording. That is criterion
    --            2's failure, live: the first real Brookhaven recording
    --            measured uid -1014 at 360.726 studs against a 360 leave
    --            radius.
    COL = {
        exempt  = Color3.fromRGB( 88, 142, 252),  -- player/viewmodel: never culled
        inside  = Color3.fromRGB( 96, 220, 132),  -- inside enter radius, recording
        band    = Color3.fromRGB(240, 190,  70),  -- DEAD BAND, still recording
        pending = Color3.fromRGB(206, 130, 246),  -- inside enter radius, NOT recording
        waiting = Color3.fromRGB(150, 156, 168),  -- dead band, not recording
        outNot  = Color3.fromRGB(110,  96,  96),  -- past leave radius, not recording
        over    = Color3.fromRGB(236,  90,  90),  -- past leave radius, STILL recording
        unknown = Color3.fromRGB(180, 120, 220),  -- distance not known to the rule
    },
    BAND_TEXT = { ["in"] = "IN", band = "DEAD BAND", out = "PAST LEAVE" },

    -- [2.5.3/DVALERT] Short names for the banner's hidden-row census. Keyed
    -- by `Tracker.rowState`, same as COL, so a state can never acquire a
    -- colour and no name or the reverse.
    STATE_TAG = {
        exempt = "exempt", inside = "in", band = "dead-band",
        pending = "IN-NOT-REC", waiting = "band-not-rec",
        outNot = "out", over = "PAST-LEAVE-REC", unknown = "unknown",
    },
}

-- [2.5.3/DVALERT] The state tree that used to live here is now
-- `Tracker.rowState`, because `Tracker:debugRows` needs the same answer to
-- decide what the cap may not hide, and two copies of it would have been two
-- opinions. `COL` is keyed by exactly the names that function returns.
function rec.debugView:_colour(r)
    return self.COL[r.state or Tracker.rowState(r)] or self.COL.unknown
end

function rec.debugView:_ensureGui()
    if self.folder and self.folder.Parent then return end
    local parent = getUIParent()
    if not parent then return end
    -- A Folder, not a ScreenGui: a BillboardGui is itself a LayerCollector and
    -- must not be nested inside another one.
    self.folder = mk("Folder", { Name = "ROCORDER_DebugView" })
    self.folder.Parent = parent
    self.pool = {}

    local bgui = mk("ScreenGui", {
        Name           = "Banner",
        DisplayOrder   = 999985,
        ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
    }, self.folder)
    local box = mk("Frame", {
        Name                   = "Box",
        AnchorPoint            = Vector2.new(0.5, 0),
        Position               = UDim2.new(0.5, 0, 0, 8),
        Size                   = UDim2.fromOffset(620, 24),
        BackgroundColor3       = THEME.bg,
        BackgroundTransparency = 0.25,
        BorderSizePixel        = 0,
    }, bgui)
    corner(box, 6)
    self.banner = mk("TextLabel", {
        Name                   = "Text",
        BackgroundTransparency = 1,
        Size                   = UDim2.fromScale(1, 1),
        Font                   = THEME.fontMono,
        TextSize               = 13,
        TextColor3             = THEME.subtext,
        Text                   = "",
    }, box)
    self.bannerText  = ""
    self.bannerColor = THEME.subtext
end

function rec.debugView:_slot(i)
    local s = self.pool[i]
    if s then return s end
    local bb = mk("BillboardGui", {
        Name           = "DV" .. i,
        Size           = UDim2.fromOffset(self.W, self.H),
        StudsOffset    = Vector3.new(0, 3.4, 0),
        AlwaysOnTop    = true,
        LightInfluence = 0,
        Enabled        = false,
    }, self.folder)
    local bg = mk("Frame", {
        Size                   = UDim2.fromScale(1, 1),
        BackgroundColor3       = THEME.bg,
        BackgroundTransparency = 0.25,
        BorderSizePixel        = 0,
    }, bb)
    corner(bg, 5)
    local st = mk("UIStroke", {
        Color = THEME.border, Thickness = 2,
        ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
    }, bg)
    -- No UIListLayout on purpose: a layout is a per-change 2D pass and two
    -- labels at fixed offsets need none.
    local title = mk("TextLabel", {
        BackgroundTransparency = 1,
        Position       = UDim2.fromOffset(6, 1),
        Size           = UDim2.new(1, -12, 0, 16),
        Font           = THEME.fontBold, TextSize = 13,
        TextColor3     = THEME.text, Text = "",
        TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate   = Enum.TextTruncate.AtEnd,
    }, bg)
    local detail = mk("TextLabel", {
        BackgroundTransparency = 1,
        Position       = UDim2.fromOffset(6, 17),
        Size           = UDim2.new(1, -12, 0, 16),
        Font           = THEME.fontMono, TextSize = 12,
        TextColor3     = THEME.subtext, Text = "",
        TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate   = Enum.TextTruncate.AtEnd,
    }, bg)
    s = { bb = bb, bg = bg, stroke = st, title = title, detail = detail,
          cTitle = "", cDetail = "", cColor = THEME.border,
          cAdornee = nil, cEnabled = false }
    self.pool[i] = s
    return s
end

function rec.debugView:hide()
    self.shown = false
    for i = 1, #self.pool do
        local s = self.pool[i]
        if s.cEnabled then
            s.bb.Enabled = false; s.cEnabled = false
            s.bb.Adornee = nil;   s.cAdornee = nil
        end
    end
    if self.banner and self.bannerText ~= "" then
        self.banner.Text = ""; self.bannerText = ""
    end
end

function rec.debugView:update(cfg)
    self:_ensureGui()
    if not self.folder then return end
    local cap = math.max(1, math.floor(cfg.DEBUG_VIEW_MAX or 24))
    -- [2.5.3/DVALERT] `census` is taken over the UNTRUNCATED set.
    local rows, total, census = rec.tracker:debugRows(cfg, cap)
    local drawn = 0
    for i = 1, #rows do
        local r = rows[i]
        -- A row with no live anchor has nothing in the world to hang a label
        -- on. It is still counted in `total`, so the banner shows it as
        -- undrawn instead of the row quietly vanishing.
        if r.anchor then
            drawn = drawn + 1
            local s = self:_slot(drawn)
            if s.cAdornee ~= r.anchor then
                s.bb.Adornee = r.anchor; s.cAdornee = r.anchor
            end
            if not s.cEnabled then
                s.bb.Enabled = true; s.cEnabled = true
            end
            local nm = r.name
            if #nm > 18 then nm = nm:sub(1, 17) .. "..." end
            -- [2.5.3/ONEROSTER] `r.source`, not `r.kind`: one name for
            -- one concept now that one function produces it.
            local title = fmt("%s  %s  uid %d", r.source, nm, r.uid)
            local dtxt
            if r.dist == nil then
                dtxt = "dist unknown"
            else
                -- Whole studs on purpose: the underlying float changes every
                -- frame while walking, and writing text only when the
                -- DISPLAYED value changes is the difference between ~5 writes
                -- a second and one per update.
                dtxt = fmt("%d studs", math.floor(r.dist + 0.5))
            end
            local detail
            if r.exempt then
                detail = fmt("%s  never culled  %d/%d slots  REC",
                    dtxt, r.present, r.slots)
            else
                detail = fmt("%s  %s  %d/%d slots  %s", dtxt,
                    self.BAND_TEXT[r.band or ""] or "?",
                    r.present, r.slots,
                    r.inScope and "REC" or fmt("not rec (%d culled)", r.culled))
            end
            if s.cTitle  ~= title  then s.title.Text  = title;  s.cTitle  = title  end
            if s.cDetail ~= detail then s.detail.Text = detail; s.cDetail = detail end
            local col = self:_colour(r)
            if s.cColor ~= col then
                s.stroke.Color = col; s.detail.TextColor3 = col; s.cColor = col
            end
        end
    end
    for i = drawn + 1, #self.pool do
        local s = self.pool[i]
        if s.cEnabled then
            s.bb.Enabled = false; s.cEnabled = false
            s.bb.Adornee = nil;   s.cAdornee = nil
        end
    end

    if self.banner then
        local R, L = Tracker.radiusBounds(cfg)
        local capped = total > cap
        local mean = (self.updates > 0) and (self.sumMs / self.updates) or 0
        -- [2.5.3/DVALERT]  SAY WHAT IS HIDDEN, NOT ONLY HOW MUCH.
        -- "(CAPPED at 24)" was count-honest and state-silent: it was the
        -- banner shown while all six past-the-leave-radius subjects were
        -- undrawn. Alert states are now promoted into the window, so a hidden
        -- alert means the window is FULL of alerts -- the loudest state this
        -- view has -- and it gets named first and explicitly.
        local capTxt = ""
        if capped and census then
            local parts = {}
            for _, st in ipairs({ "over", "pending" }) do
                local n = census.hiddenBy[st]
                if n and n > 0 then
                    parts[#parts + 1] = fmt("%d %s", n,
                        self.STATE_TAG[st] or st)
                end
            end
            local other = (census.hidden or 0) - (census.hiddenAlert or 0)
            if other > 0 then parts[#parts + 1] = fmt("%d other", other) end
            capTxt = fmt("  (CAPPED at %d; %d hidden: %s)", cap,
                census.hidden or 0,
                (#parts > 0) and table.concat(parts, ", ") or "none")
        elseif capped then
            capTxt = fmt("  (CAPPED at %d)", cap)
        end
        -- Alerts DRAWN are stated too, because the whole point of the promotion
        -- is that the user can see they exist without counting labels.
        local alertTxt = ""
        if census then
            local shown = 0
            for _, st in ipairs({ "over", "pending" }) do
                local n = (census.by[st] or 0) - (census.hiddenBy[st] or 0)
                shown = shown + math.max(0, n)
            end
            if shown > 0 then
                alertTxt = fmt("   ALERT %d", shown)
            end
        end
        local txt = fmt(
            "ROCORDER live view   drawn %d / tracked %d%s%s   enter %d / leave %d"
         .. "   view %.2f ms avg, %.2f ms worst",
            drawn, total, capTxt, alertTxt,
            R, math.floor(L + 0.5), mean, self.maxMs)
        if self.bannerText ~= txt then
            self.banner.Text = txt; self.bannerText = txt
        end
        local bc = (capped or alertTxt ~= "") and THEME.danger or THEME.subtext
        if self.bannerColor ~= bc then
            self.banner.TextColor3 = bc; self.bannerColor = bc
        end
    end
    self.shown = true
end

-- Throttled entry point. Timed, because the brief that asked for this view
-- said "MEASURE ITS COST", and a number the feature reports about itself at
-- the user's real subject count beats one an offline harness infers.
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
    self.lastMs  = ms
    self.updates = self.updates + 1
    self.sumMs   = self.sumMs + ms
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
        ticks   = detailRow("Ticks / size",    2),
        buffer  = detailRow("Replay buffer",   3),
        -- [2.5.2/RECTAB] was "Players tracked", from the era when players
        -- were the only source. It now carries the per-source breakdown.
        tracked = detailRow("Tracked", 4),
        distance = detailRow("From start", 5),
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


-- ----------------------------------------------------------------------------
-- [2.5.2/RECTAB]  THE RECORD TAB'S DEBUG PANELS.
--
-- The complaint that produced these, in the user's words: "the record tab
-- doesnt really show me anything it records. before it was obvious because it
-- showed the players that it is recording, but now that we have more sources i
-- would want a better debug way of seeing stuff."
--
-- That is a correct report of a real regression in usefulness. The panel said
-- "Players tracked: 4" in a world that has had players, discovered rigs,
-- vehicles, skinned meshes, moving assemblies, a viewmodel and a camera since
-- 2.2.0, and it said nothing at all about the counters `#H` has been carrying
-- the whole time. A quarter-second discovery stall every three seconds was
-- invisible for months because `lastScanMs` was in every health record and on
-- no screen.
--
-- Two panels, both fed by ONE `Tracker:rosterSnapshot` per repaint:
--
--   HEALTH   the numbers that decide whether the file is worth keeping -- the
--            achieved rate, the pad fraction, the discovery scan cost stated
--            IN FRAMES as well as in milliseconds, and the refusal and
--            blindness counters. Plus the panel's own cost, because an
--            instrument that does not measure itself is how this was missed.
--   SOURCES  one row per tracked entity, grouped by source, each row carrying
--            distance, slot/joint counts, scope, and whether it is CURRENTLY
--            REACHING THE FILE. A group whose source is switched off says so,
--            so "0 vehicles" can never be misread as "no vehicles nearby".
--
-- Both pool: rows and group headers are created once per key and re-texted
-- after that, and every write is guarded by a comparison. Roblox GUI writes
-- were measured at roughly 1.6 us each plus about as much again in the 2D
-- layout pass, so an unguarded repaint of 70 rows x 4 properties is real frame
-- time, and this panel of all panels does not get to add frame time silently.
--
-- ONE chunk-level local for the whole thing. rocorder.lua already declares 205
-- locals at chunk scope; a debug panel is not worth spending that budget on.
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

function RECTAB.health(parent, order)
    return RECTAB.kv(parent, order, "Capture health",
        "the recorder's own counters, the ones `#H` has always carried and no "
            .. "screen ever showed. The scan line is the 252 ms one.",
        {
            { "rate",     "Rate"       },
            { "scan",     "Discovery"  },
            { "subjects", "Subjects"   },
            { "blind",    "Blind"      },
            { "panel",    "This panel" },
        })
end

-- Fixed group order. A group exists on screen whether or not it has rows,
-- because "no vehicles found" and "world subjects are switched off" are
-- different facts and the old panel could express neither of them.
RECTAB.GROUPS = {
    { key = "player",    label = "PLAYERS",    src = "players"   },
    { key = "viewmodel", label = "VIEWMODEL",  src = "viewmodel" },
    { key = "rig",       label = "NPC RIGS",   src = "subjects"  },
    { key = "vehicle",   label = "VEHICLES",   src = "subjects"  },
    { key = "skinned",   label = "SKINNED",    src = "subjects"  },
    { key = "assembly",  label = "ASSEMBLIES", src = "subjects"  },
    { key = "camera",    label = "CAMERA",     src = "camera"    },
}

-- [2.5.3/UNLISTED]  THE GROUP LIST IS DERIVED FROM THE ROWS, NOT ONLY FROM
-- THE LITERAL ABOVE.
--
-- Both readers used to iterate `RECTAB.GROUPS` and draw `byGroup[gd.key]`. A
-- row whose `source` is not one of those seven keys was therefore built by
-- `rosterSnapshot`, counted in `total` and in `emitting`, and DRAWN BY
-- NOTHING -- invisible, with the totals quietly failing to add up. The
-- classifier's own fallback (`e.subjectKind or "subject"`) produces exactly
-- such a key whenever a subject reaches the tracker without a kind, and so
-- does any kind added to `Subjects.scan` after this literal was written.
--
-- A panel that can hide a row is the defect this panel exists to prevent, so
-- the list is now GROUPS plus every source the snapshot actually contains.
-- An unlisted key gets a header of its own, named and coloured as a fault:
-- the row is visible AND the reason it was nearly invisible is on screen.
-- `src = nil` means "no source toggle governs this" -- the rows exist, so
-- something produced them, and guessing which toggle would be inventing.
function RECTAB.groupList(roster)
    local out, named = {}, {}
    for _, gd in ipairs(RECTAB.GROUPS) do
        out[#out + 1] = gd
        named[gd.key] = true
    end
    local extra = {}
    for _, r in ipairs(roster.rows) do
        if not named[r.source] then
            named[r.source] = true
            extra[#extra + 1] = r.source
        end
    end
    if #extra == 0 then return out end
    table.sort(extra)
    for _, k in ipairs(extra) do
        out[#out + 1] = { key = k, unlisted = true, src = nil,
            label = string.upper(tostring(k)) .. "  (UNLISTED SOURCE)" }
    end
    return out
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
        Text = "row \xE2\x86\x92  distance \xC2\xB7 slots/joints \xC2\xB7 scope "
            .. "\xC2\xB7 state.   * marks a distance measured right now "
            .. "(players are never radius-culled); a bare number is the radius "
            .. "rule's own last comparison.",
        Font = THEME.fontReg, TextSize = 10, TextColor3 = THEME.subtext,
        BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 26),
        TextWrapped = true, TextYAlignment = Enum.TextYAlignment.Top,
        TextXAlignment = Enum.TextXAlignment.Left, LayoutOrder = 3 }, panel)

    local rowsHost = mk("Frame", { BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
        LayoutOrder = 4 }, panel)
    vlist(rowsHost, 2)

    return { panel = panel, summary = summary, rowsHost = rowsHost,
             rows = {}, heads = {} }
end

local function buildRecordView(parent)
    -- ScrollingFrame so content (especially the Assets panel's per-player
    -- list) never collides with the bottom footer. Same pattern as Settings.
    local view = mk("ScrollingFrame", {
        BackgroundTransparency = 1,
        Size = UDim2.fromScale(1, 1),
        CanvasSize = UDim2.new(0, 0, 0, 0),
        AutomaticCanvasSize = Enum.AutomaticSize.Y,
        ScrollBarThickness = 6,
        ScrollBarImageColor3 = THEME.border,
        BorderSizePixel = 0,
    }, parent)
    pad(view, 16); vlist(view, 12)

    local status = buildStatusPanel(view)

    local recordBtn = buildButton(view, "Start Recording", "primary", 2)
    recordBtn.Size = UDim2.new(1, 0, 0, 44)
    recordBtn.TextSize = 16

    local replayBtn = buildButton(view, "Save Instant Replay", "secondary", 3)
    replayBtn.Size = UDim2.new(1, 0, 0, 38)
    -- track the stroke ref so _refreshStatus can dim it when IR is off
    for _, c in ipairs(replayBtn:GetChildren()) do
        if c:IsA("UIStroke") then replayBtn:SetAttribute("StrokeRef", c.Name) end
    end

    local irRow = mk("Frame", { BackgroundColor3 = THEME.panel, BorderSizePixel = 0,
        Size = UDim2.new(1, 0, 0, 40), LayoutOrder = 4 }, view)
    corner(irRow, 6); pad(irRow, 12, 0)
    mk("TextLabel", { Text = "Instant Replay (continuous buffer)",
        Font = THEME.fontReg, TextSize = 14, TextColor3 = THEME.text,
        BackgroundTransparency = 1, Size = UDim2.new(1, -60, 1, 0),
        TextXAlignment = Enum.TextXAlignment.Left }, irRow)
    local irToggle = mk("TextButton", { Text = "OFF", Font = THEME.fontBold,
        TextSize = 13, TextColor3 = Color3.new(1,1,1),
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

    ---- [2.5.2/RECTAB] Capture health + the live source list ----
    local health  = RECTAB.health(view, 5)
    local sources = RECTAB.sources(view, 6)

    ---- Players panel: live roster + per-player record include/exclude ----
    -- Kept, and kept FIRST-CLASS: tap-to-include/exclude is how the user
    -- selects "only me", and the source list above is a reader, not a
    -- replacement for it. Moved to LayoutOrder 7 to sit under the panels.
    local filter = buildPlayerFilterPanel(view, 7)

    ---- Assets panel: aggregate progress + per-player breakdown ----
    local assetPanel = mk("Frame", {
        BackgroundColor3 = THEME.panel, BorderSizePixel = 0,
        Size = UDim2.new(1, 0, 0, 0),
        AutomaticSize = Enum.AutomaticSize.Y,
        LayoutOrder = 8,
    }, view)
    corner(assetPanel, 8); pad(assetPanel, 14, 12, 14, 12); vlist(assetPanel, 8)

    mk("TextLabel", { Text = "Assets",
        Font = THEME.fontBold, TextSize = 13, TextColor3 = THEME.accent,
        BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 16),
        TextXAlignment = Enum.TextXAlignment.Left, LayoutOrder = 1 }, assetPanel)

    local assetHeadline = mk("TextLabel", {
        Text = "extractor idle — no players tracked yet",
        Font = THEME.fontMono, TextSize = 12, TextColor3 = THEME.text,
        BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 16),
        TextXAlignment = Enum.TextXAlignment.Left, LayoutOrder = 2 }, assetPanel)

    -- progress bar
    local barBg = mk("Frame", { BackgroundColor3 = THEME.bg, BorderSizePixel = 0,
        Size = UDim2.new(1, 0, 0, 6), LayoutOrder = 3 }, assetPanel)
    corner(barBg, 3)
    local barFill = mk("Frame", { BackgroundColor3 = THEME.accent,
        BorderSizePixel = 0, Size = UDim2.new(0, 0, 1, 0) }, barBg)
    corner(barFill, 3)

    local assetStats = mk("TextLabel", {
        Text = "", Font = THEME.fontMono, TextSize = 11,
        TextColor3 = THEME.subtext, BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, 14),
        TextXAlignment = Enum.TextXAlignment.Left, LayoutOrder = 4 }, assetPanel)

    -- separator
    mk("Frame", { BackgroundColor3 = THEME.border, BorderSizePixel = 0,
        BackgroundTransparency = 0.5,
        Size = UDim2.new(1, 0, 0, 1), LayoutOrder = 5 }, assetPanel)

    -- per-player rows (rebuilt each refresh)
    local playerList = mk("Frame", {
        BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, 0),
        AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 6 }, assetPanel)
    vlist(playerList, 2)

    return {
        view = view, status = status,
        recordBtn = recordBtn, replayBtn = replayBtn,
        irToggle = irToggle, refreshIrToggle = refreshIrToggle,
        filter = filter,
        health = health, sources = sources,
        assetPanel = assetPanel,
        assetHeadline = assetHeadline,
        assetStats = assetStats,
        assetBarFill = barFill,
        assetPlayerList = playerList,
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
                Size = UDim2.new(1, -56, 0, 18),
                TextXAlignment = Enum.TextXAlignment.Left,
                TextTruncate = Enum.TextTruncate.AtEnd }, row)
            -- 2.0.0 / fix 4: an interrupted recording is now labelled where the
            -- user looks, instead of listing as an ordinary one and failing in
            -- Blender ten minutes later. `complete == nil` is a pre-2.0 file
            -- that predates the flag and is NOT reported either way.
            local broken = (f.complete == false) or (f.hasRig == false)
            if broken or f.isClip then
                local pillText  = broken and "INCOMPLETE" or "CLIP"
                local pillColor = broken and THEME.danger or THEME.accent
                local pillW     = broken and 84 or 46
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

            -- Delete: full recording wipe.
            local del = mk("TextButton", { Text = "Delete",
                Font = THEME.fontBold, TextSize = 12, TextColor3 = Color3.new(1,1,1),
                BackgroundColor3 = THEME.danger, BorderSizePixel = 0,
                AutoButtonColor = false, LayoutOrder = 3,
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
    plannedCard("Audio events",
        "SoundService cues with timestamps for post-sync.", order)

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
    mk("TextLabel", { Text = "v" .. ROCORDER_VERSION,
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


-- [2.5.2/RECTAB]  LIVE HEALTH READOUT.
--
-- THRESHOLDS, AND WHY THEY ARE DERIVED. A colour that fires on the normal case
-- gets ignored, which is the same end state as having no colour at all.
--
--   * amber on a rate below 29/30 of the requested one. That is
--     `RATE_AGREE_LO` in recorder_v2/validate_latest.py, RECOMPUTED here from
--     its own derivation -- one dropped frame in thirty -- rather than copied
--     as a literal. Copying that literal is a mistake this project has already
--     made once and it was 0.069% wide of the sentence describing it. So the
--     live panel goes amber at the point the offline gate would begin
--     disagreeing with the file's declared rate, not at a number somebody
--     liked the look of.
--   * red on a discovery scan costing a WHOLE FRAME at the requested rate,
--     amber at a quarter of one. 1000/TICK_RATE ms is the entire frame budget
--     and the scan is synchronous. The user's measured 252 ms at 30 Hz is 7.57
--     whole frames; this prints that sentence rather than a millisecond count
--     with nothing to compare it against.
--   * the pad fraction is `padSlots / (tickCount + padSlots)`, the SAME
--     expression the Files tab prints for a saved recording, so the live
--     reading and the file's reading cannot disagree.
function UI:_refreshHealth(roster)
    local ctl = self.recordCtl
    if not ctl or not ctl.health then return end
    local setTxt, setCol = RECTAB.setTxt, RECTAB.setCol
    local v = ctl.health.v
    local h = roster.health or {}
    local want = tonumber(rec.cfg.TICK_RATE) or 30
    if want < 1 then want = 1 end
    local frameMs = 1000.0 / want
    local rateAgreeLo = (30.0 - 1.0) / 30.0

    local s = rec.session
    if s then
        local el = s:elapsed()
        local ach = el > 0 and (s.tickCount / el) or 0
        local padded = s.padSlots or 0
        local tot = (s.tickCount or 0) + padded
        local pct = tot > 0 and (100.0 * padded / tot) or 0
        setTxt(v.rate, fmt(
            "%.2f / %d Hz  \xC2\xB7  %d padded (%.1f%%)  \xC2\xB7  %d f  \xC2\xB7  %s",
            ach, want, padded, pct, s.tickCount or 0,
            humanBytes(s.bytesWritten or 0)))
        local col = THEME.success
        if ach < want * 0.8 or pct >= 10 then
            col = THEME.danger
        elseif ach < want * rateAgreeLo or padded > 0 then
            col = THEME.warn
        end
        setCol(v.rate, col)
    elseif rec.cfg.IR_ENABLED and rec.replay then
        setTxt(v.rate, fmt(
            "instant replay buffering  \xC2\xB7  %.1f s  \xC2\xB7  %d frames",
            rec.replay:seconds(), rec.replay.count))
        setCol(v.rate, THEME.subtext)
    else
        setTxt(v.rate, "idle")
        setCol(v.rate, THEME.subtext)
    end

    if roster.scanFailed then
        setTxt(v.scan, "*** SCAN FAILED \xE2\x80\x94 the subject list is stale ***")
        setCol(v.scan, THEME.danger)
    elseif h.lastScanMs then
        local ms = h.lastScanMs
        setTxt(v.scan, fmt(
            "%.1f ms = %.2f frames @ %d Hz  \xC2\xB7  %d scans  \xC2\xB7  every %.1f s%s",
            ms, ms / frameMs, want, h.scans or 0,
            tonumber(rec.cfg.DISCOVER_INTERVAL) or 3.0,
            roster.scanBusy and "  \xC2\xB7  SCANNING" or ""))
        local col = THEME.success
        if ms >= frameMs then col = THEME.danger
        elseif ms >= frameMs * 0.25 then col = THEME.warn end
        setCol(v.scan, col)
    elseif not roster.sources.subjects then
        setTxt(v.scan, "world subjects OFF \xE2\x80\x94 no discovery scan runs")
        setCol(v.scan, THEME.subtext)
    else
        setTxt(v.scan, "no scan has completed yet")
        setCol(v.scan, THEME.subtext)
    end

    setTxt(v.subjects, fmt(
        "%d seen  \xC2\xB7  %d candidates  \xC2\xB7  %d refused by radius  "
        .. "\xC2\xB7  %d deferred  \xC2\xB7  %d cap ticks",
        h.subjects or 0, h.candidates or 0, h.outOfRadius or 0,
        h.deferred or 0, h.cappedTicks or 0))
    setCol(v.subjects, ((h.deferred or 0) > 0 or (h.cappedTicks or 0) > 0)
        and THEME.warn or THEME.text)

    setTxt(v.blind, fmt(
        "origin %s  \xC2\xB7  %d blind ticks  \xC2\xB7  %d rigs unresolved  "
        .. "\xC2\xB7  %d oversize",
        tostring(roster.originMode or h.originMode or "?"),
        h.originBlind or 0, h.rigsUnresolved or 0, h.oversize or 0))
    local bcol = THEME.text
    if not roster.originReadable then
        bcol = THEME.danger
    elseif (h.originBlind or 0) > 0 or (h.rigsUnresolved or 0) > 0 then
        bcol = THEME.warn
    end
    setCol(v.blind, bcol)

    -- THE PANEL MEASURES ITSELF, because the overlay rule applies here too and
    -- this is the panel whose whole purpose is showing a cost nobody measured.
    -- `max` includes the very first repaint -- the one that CONSTRUCTS every
    -- row -- and that is stated rather than filtered out, because filtering it
    -- would be the instrument flattering itself.
    local n = self._panelN or 0
    if n > 0 then
        setTxt(v.panel, fmt(
            "%.3f ms last  \xC2\xB7  %.3f avg  \xC2\xB7  %.3f max (incl. first "
            .. "build)  \xC2\xB7  %d repaints",
            self._panelMs or 0, (self._panelSum or 0) / n,
            self._panelMax or 0, n))
        setCol(v.panel, ((self._panelMs or 0) >= frameMs * 0.25)
            and THEME.warn or THEME.success)
    else
        setTxt(v.panel, "measuring\xE2\x80\xA6")
        setCol(v.panel, THEME.subtext)
    end
end

-- [2.5.2/RECTAB]  THE LIVE SOURCE LIST.
--
-- Rows and group headers are pooled and keyed (by uid, and by group key), so a
-- repaint re-texts what already exists and only constructs for a genuinely new
-- entity. Every write goes through the guarded setters. A row is dropped only
-- when its uid leaves `Tracker.tracked` -- NOT when it stops emitting, because
-- "present but silent" is the state worth seeing and deleting the row is
-- exactly how you hide it.
function UI:_refreshSources(roster)
    local ctl = self.recordCtl
    if not ctl or not ctl.sources then return end
    local setTxt, setCol, setOrder = RECTAB.setTxt, RECTAB.setCol, RECTAB.setOrder
    local sp = ctl.sources
    local writing = (rec.session ~= nil)
        or (rec.cfg.IR_ENABLED and rec.replay ~= nil)

    setTxt(sp.summary, fmt(
        "%d entities  \xC2\xB7  %d emitting  \xC2\xB7  radius %d enter / %d leave"
        .. "  \xC2\xB7  origin %s",
        roster.total, roster.emitting,
        math.floor(roster.radius + 0.5), math.floor(roster.leaveRadius + 0.5),
        tostring(roster.originMode)))
    -- Writing a file, entities tracked, and NONE of them reaching it: the
    -- failure this whole panel exists to make impossible to miss.
    setCol(sp.summary, (writing and roster.total > 0 and roster.emitting == 0)
        and THEME.danger or THEME.text)

    local byGroup = {}
    for _, r in ipairs(roster.rows) do
        local g = byGroup[r.source]
        if not g then g = {}; byGroup[r.source] = g end
        g[#g + 1] = r
    end

    -- [2.5.3/UNLISTED] derived from the snapshot, so no row can be silently
    -- undrawn. Headers are pooled by key and reaped below when a key leaves.
    local groups = RECTAB.groupList(roster)
    local seenHead = {}
    local seen, order = {}, 0
    for _, gd in ipairs(groups) do
        order = order + 1
        seenHead[gd.key] = true
        local head = sp.heads[gd.key]
        if not head then
            head = mk("TextLabel", { Font = THEME.fontBold, TextSize = 10,
                TextColor3 = THEME.subtext, BackgroundTransparency = 1,
                Size = UDim2.new(1, 0, 0, 14),
                TextXAlignment = Enum.TextXAlignment.Left }, sp.rowsHost)
            sp.heads[gd.key] = head
        end
        setOrder(head, order)

        -- `src == nil` is an unlisted group: no toggle governs it, and the
        -- rows are right there, so it is on by definition.
        local on = (gd.src == nil) or roster.sources[gd.src]
        local list = byGroup[gd.key] or {}
        local nEmit = 0
        for _, r in ipairs(list) do
            if r.emitting then nEmit = nEmit + 1 end
        end

        if gd.key == "camera" then
            -- The camera is not a tracked entity -- the tick loop appends its
            -- own `{cam=...}` column after `Tracker:snapshot` returns -- so it
            -- gets a line and not a row. A row would imply a slot table it
            -- does not have.
            if not on then
                setTxt(head, gd.label .. "  \xE2\x80\x94  SOURCE OFF")
                setCol(head, THEME.subtext)
            elseif not roster.cameraReadable then
                setTxt(head, gd.label
                    .. "  \xE2\x80\x94  ON, but workspace.CurrentCamera is nil")
                setCol(head, THEME.danger)
            elseif roster.cameraEmitting then
                setTxt(head, fmt("%s  \xC2\xB7  emitting  \xC2\xB7  %d cols",
                    gd.label, roster.cameraTicks or 0))
                setCol(head, THEME.success)
            elseif writing then
                -- [2.5.3/CAMTICK] ON, a file is being written, and no camera
                -- column has reached a frame inside the freshness window.
                -- 2.5.2 printed "emitting" here because it read the setting.
                setTxt(head, fmt("%s  \xE2\x80\x94  ON, but NO COLUMN"
                    .. " (%d this recording)", gd.label, roster.cameraTicks or 0))
                setCol(head, THEME.danger)
            else
                setTxt(head, gd.label .. "  \xC2\xB7  idle")
                setCol(head, THEME.subtext)
            end
        elseif gd.unlisted then
            -- Loud on purpose. Reaching here means either a new subject kind
            -- exists that RECTAB.GROUPS does not name, or an entry is marked
            -- isSubject with no subjectKind. Both are defects, and both used
            -- to present as a row that simply was not there.
            setTxt(head, fmt("%s  %d  \xC2\xB7  %d emitting", gd.label,
                #list, nEmit))
            setCol(head, THEME.danger)
        elseif not on then
            setTxt(head, gd.label .. "  \xE2\x80\x94  SOURCE OFF")
            setCol(head, THEME.subtext)
        elseif #list == 0 then
            setTxt(head, gd.label .. "  \xE2\x80\x94  none found")
            setCol(head, THEME.subtext)
        else
            setTxt(head, fmt("%s  %d  \xC2\xB7  %d emitting",
                gd.label, #list, nEmit))
            setCol(head, (writing and nEmit == 0) and THEME.danger or THEME.accent)
        end

        for _, r in ipairs(list) do
            order = order + 1
            seen[r.uid] = true
            local row = sp.rows[r.uid]
            if not row then
                row = RECTAB.row(sp.rowsHost)
                sp.rows[r.uid] = row
            end
            setOrder(row.frame, order)

            local dist = "\xE2\x80\x94"
            if r.dist then
                dist = fmt("%.0f%s", r.dist, r.distLive and "*" or "")
            end
            local state
            if r.emitting then state = "REC"
            elseif not r.live then state = "no live part"
            elseif (r.culled or 0) > 0 then state = fmt("culled %d", r.culled)
            else state = "silent" end

            setTxt(row.name, fmt("[%d] %s", r.uid, tostring(r.name)))
            setTxt(row.meta, fmt("%s \xC2\xB7 %dp/%dj \xC2\xB7 %s \xC2\xB7 %s",
                dist, r.slots or 0, r.joints or 0, tostring(r.scope), state))
            local c = r.emitting and THEME.text or THEME.subtext
            setCol(row.name, c)
            setCol(row.meta, c)
            local dcol = THEME.standby
            if r.emitting then dcol = THEME.success
            elseif not r.live then dcol = THEME.danger
            elseif r.scope == "out" then dcol = THEME.warn end
            if row.dot.BackgroundColor3 ~= dcol then
                row.dot.BackgroundColor3 = dcol
            end
        end
    end

    for uid, row in pairs(sp.rows) do
        if not seen[uid] then
            pcall(function() row.frame:Destroy() end)
            sp.rows[uid] = nil
        end
    end
    -- [2.5.3/UNLISTED] Unlisted groups come and go with the rows that caused
    -- them, so their headers must too -- otherwise the panel keeps a red
    -- "0 emitting" header for a fault that has cleared, which is the same
    -- class of lie in the other direction.
    for key, head in pairs(sp.heads) do
        if not seenHead[key] then
            pcall(function() head:Destroy() end)
            sp.heads[key] = nil
        end
    end
end

function UI:_refreshStatus()
    local ctl = self.recordCtl; if not ctl then return end
    local s = ctl.status
    local active = rec:IsRecording()
    if active then
        s.dot.BackgroundColor3 = THEME.recording
        s.statusLabel.Text = "Recording"
        ctl.recordBtn.Text = "Stop Recording"
        setButtonColors(ctl.recordBtn, THEME.danger, THEME.dangerHi)
        s.fields.time.Text = humanDuration(rec.session:elapsed())
        -- LIVE health, 2.0.0. The user used to get a dot and nothing else, so
        -- a session delivering 19 Hz against a 30 Hz request looked exactly
        -- like a clean one until Blender failed. Now the achieved rate is on
        -- screen while it happens, and it says PADDED when it is behind.
        local el  = rec.session:elapsed()
        local ach = el > 0 and (rec.session.tickCount / el) or 0
        local want = rec.session.cfg.TICK_RATE
        s.fields.ticks.Text = fmt("%d f · %.1f/%d Hz%s · %s",
            rec.session.tickCount, ach, want,
            (rec.session.padSlots > 0)
                and fmt(" · PADDED %d", rec.session.padSlots) or "",
            humanBytes(rec.session.bytesWritten + 0))
    elseif rec.cfg.IR_ENABLED then
        s.dot.BackgroundColor3 = THEME.accent
        s.statusLabel.Text = "Instant Replay (buffering)"
        ctl.recordBtn.Text = "Start Recording"
        setButtonColors(ctl.recordBtn, THEME.accent, THEME.accentHi)
        s.fields.time.Text = "—"
        s.fields.ticks.Text = "—"
    else
        s.dot.BackgroundColor3 = THEME.standby
        s.statusLabel.Text = "Idle"
        ctl.recordBtn.Text = "Start Recording"
        setButtonColors(ctl.recordBtn, THEME.accent, THEME.accentHi)
        s.fields.time.Text = "—"
        s.fields.ticks.Text = "—"
    end
    if rec.cfg.IR_ENABLED and rec.replay then
        s.fields.buffer.Text = fmt("%.1fs / %ds (%d frames)",
            rec.replay:seconds(), rec.cfg.IR_BUFFER_SEC, rec.replay.count)
    else
        s.fields.buffer.Text = "off"
    end
    -- [2.5.2/RECTAB] ONE roster snapshot per repaint, shared by the status
    -- row, the health panel and the source list. Three readers of one
    -- snapshot cannot disagree with each other, and the cost is paid once.
    -- What used to be here was `#rec.tracker.tracked` printed as "Players
    -- tracked", which counted vehicles and called them players.
    local roster = rec.tracker:rosterSnapshot(rec.cfg)
    do
        -- [2.5.3/UNLISTED] the same derived list the source panel draws, so
        -- the breakdown here and the rows below it are counting one
        -- population. Iterating the literal meant an unlisted source was
        -- missing from BOTH, and the only visible symptom was that these
        -- numbers no longer summed to the entity count next to them.
        local parts = {}
        -- [2.5.3/UNLISTED] + compile fix: the call is HOISTED out of the
        -- `for ... in` expression. `ipairs(f(x))` calls `f` exactly once,
        -- so this is semantically identical -- but inlined here it made
        -- the whole file stop compiling, SILENTLY (no diagnostic survives
        -- Studio's output truncation). MEASURED by bisect: this one line
        -- is the entire difference between the last compiling file
        -- (13,521 lines) and the broken one (13,630). Do not re-inline it
        -- without re-running recorder_v2/syntax_check_rocorder.py.
        local glist = RECTAB.groupList(roster)
        for _, gd in ipairs(glist) do
            local n = roster.counts[gd.key]
            if n and n > 0 then
                parts[#parts + 1] = fmt("%d %s", n, string.lower(gd.label))
            end
        end
        if #parts == 0 then
            s.fields.tracked.Text = "nothing tracked"
        else
            s.fields.tracked.Text = fmt("%s  (%d emitting)",
                table.concat(parts, " \xC2\xB7 "), roster.emitting)
        end
    end
    -- [2.5.1/STARTPOS] Distance from where Start was pressed, plus WHICH BAND
    -- that is, because the raw number is not the thing the user needs -- the
    -- thresholds are. R is the enter radius, R*H the leave radius, and the
    -- band between them is the dead band the hysteresis exists to create.
    do
        local here = (_captureOrigin())
        if rec.session and rec.startPos and here then
            local d = (here - rec.startPos).Magnitude
            -- [2.5.2/DEBUGVIEW] This used to open-code the same two clamps
            -- `_radiusVerdict` applies. It calls the one definition now, so
            -- this readout, the in-world overlay and the rule cannot drift
            -- apart. `Tracker.radiusBand` uses <= at the enter edge where
            -- this used <, so a distance exactly equal to R now reads
            -- "inside enter radius" -- which is what the RULE does with it
            -- (`d <= R`); the old strict < was the readout disagreeing with
            -- the rule on the boundary.
            local band, R, L = Tracker.radiusBand(d, rec.cfg)
            local bandText = (band == "in") and "inside enter radius"
                or (band == "band") and "IN DEAD BAND" or "PAST LEAVE RADIUS"
            s.fields.distance.Text = fmt("%.0f studs  (%s;  enter %d / leave %d)",
                d, bandText, R, math.floor(L + 0.5))
        elseif rec.session then
            s.fields.distance.Text = "origin unreadable"
        else
            s.fields.distance.Text = "—"
        end
    end
    -- replay button: grayed out when Instant Replay is off so it's obvious
    -- the button won't do anything (clicks still notify).
    if rec.cfg.IR_ENABLED then
        setButtonColors(ctl.replayBtn, THEME.panel, THEME.panelHi)
        ctl.replayBtn.TextColor3 = THEME.accent
        for _, c in ipairs(ctl.replayBtn:GetChildren()) do
            if c:IsA("UIStroke") then c.Color = THEME.accent; c.Transparency = 0 end
        end
    else
        -- equal Fill/Hover -> no hover swap when disabled
        setButtonColors(ctl.replayBtn, THEME.panel, THEME.panel)
        ctl.replayBtn.TextColor3 = THEME.subtext
        for _, c in ipairs(ctl.replayBtn:GetChildren()) do
            if c:IsA("UIStroke") then c.Color = THEME.border; c.Transparency = 0.4 end
        end
    end
    ctl.replayBtn.Text = "Save Instant Replay"
    ctl.refreshIrToggle()

    -- cross-tab: keep settings boolean toggles + key-binding labels in sync
    if self.settingsCtl then
        for key, c in pairs(self.settingsCtl.controls) do
            local d = defByKey(key)
            if d and d.type == "bool" and type(c) == "table" and c.refresh then
                c.refresh()
            elseif d and d.type == "choice" and type(c) == "table" and c.refresh then
                c.refresh()
            elseif d and d.type == "key" and typeof(c) == "Instance"
                and c:IsA("TextButton") and (not UI.keyBindBtn or UI.keyBindBtn.key ~= key) then
                c.Text = tostring(rec.cfg[key])
            end
        end
    end
    if self.sourcesCtl and self.sourcesCtl.controls then
        for _, c in pairs(self.sourcesCtl.controls) do
            if c.refresh then c.refresh() end
        end
    end

    -- footer hotkey hints — same order as the Hotkeys group in Settings
    if self.footerLabel then
        self.footerLabel.Text = fmt(
            "%s toggle window  ·  %s record  ·  %s save replay",
            rec.cfg.HOTKEY_UI, rec.cfg.HOTKEY_RECORD, rec.cfg.HOTKEY_SAVE_REPLAY)
    end

    -- [2.5.2/RECTAB] the two debug panels, from the same snapshot.
    self:_refreshHealth(roster)
    self:_refreshSources(roster)

    -- Players panel: live roster + record include/exclude toggles
    self:_refreshPlayerFilter()

    -- Assets panel: aggregate progress + per-player rows
    if ctl.assetHeadline then
        local snap = queueSnapshot()
        local total = snap.totalSeen
        -- Progress bar = (done + failed) / total. Both done and failed are
        -- "finished" states — we're not waiting on them.
        local finished = snap.done + snap.failed
        local pct = total > 0 and (finished / total) or 0
        ctl.assetBarFill.Size = UDim2.new(pct, 0, 1, 0)

        -- Sources that drive asset extraction: capturing player parts
        -- enqueues their meshes/textures; capturing the viewmodel enqueues
        -- its parts. With both off AND nothing already in flight, show the
        -- panel disabled with a hint. If items are still being processed
        -- (e.g. user just flipped sources off mid-extraction), fall through
        -- to the normal status display so progress stays visible.
        local sourcesOff = (not rec.cfg.SRC_PLAYER_PARTS)
                       and (not rec.cfg.CAPTURE_VIEWMODEL)
        local assetsDisabled = sourcesOff and total == 0
            and snap.queued == 0 and not snap.activeId

        -- Color helpers: turn the headline accent / red / green to match
        -- state at a glance.
        local headlineColor = THEME.text
        local barColor = THEME.accent

        if assetsDisabled then
            ctl.assetHeadline.Text = "Disabled — turn on <b>Player parts</b> "
                .. "or <b>POV viewmodel</b> in the Sources tab."
            ctl.assetHeadline.RichText = true
            headlineColor = THEME.subtext
            barColor = THEME.standby
            ctl.assetBarFill.Size = UDim2.new(0, 0, 1, 0)
            ctl.assetStats.Text = ""
        elseif total == 0 then
            ctl.assetHeadline.RichText = false
            if rec.session then
                ctl.assetHeadline.Text = "Recording — no assets seen yet."
            elseif rec.cfg.IR_ENABLED and rec.replay then
                ctl.assetHeadline.Text = "Buffering — no assets seen yet."
            else
                ctl.assetHeadline.Text =
                    "Idle. Start a recording or enable Instant Replay."
            end
            ctl.assetStats.Text = ""
        elseif snap.activeId then
            ctl.assetHeadline.RichText = false
            ctl.assetHeadline.Text = fmt("Extracting %s %s%s",
                snap.activeKind or "?", snap.activeId,
                snap.activePlayer and ("  (" .. snap.activePlayer .. ")") or "")
        elseif snap.queued > 0 then
            ctl.assetHeadline.RichText = false
            local tail = ""
            if snap.workerAgeSec > 5 then
                tail = fmt("  (worker silent %.0fs)", snap.workerAgeSec)
                headlineColor = THEME.danger
            end
            ctl.assetHeadline.Text = fmt("%d in queue.%s", snap.queued, tail)
        elseif snap.failed > 0 then
            ctl.assetHeadline.RichText = false
            ctl.assetHeadline.Text = fmt(
                "Done. %d extracted, %d failed.",
                snap.done, snap.failed)
            headlineColor = THEME.danger
            barColor = THEME.danger
        else
            -- All-clear: every asset extracted, nothing failed, nothing
            -- pending. Greens the headline + bar so the user sees at a
            -- glance that the next import won't be missing anything.
            ctl.assetHeadline.RichText = false
            ctl.assetHeadline.Text = fmt("All %d assets extracted.", snap.done)
            headlineColor = THEME.success
            barColor = THEME.success
        end
        ctl.assetHeadline.TextColor3 = headlineColor
        ctl.assetBarFill.BackgroundColor3 = barColor

        -- Stats line (only shown when something's happening). RichText so
        -- the failed count gets a red callout, missed gets a subtle hint
        -- in parentheses without the "of which … player left" phrasing
        -- the user found ugly.
        if not assetsDisabled and total > 0 then
            ctl.assetStats.RichText = true
            local function clrTag(c)
                return fmt('<font color="rgb(%d,%d,%d)">',
                    math.floor(c.R * 255 + 0.5),
                    math.floor(c.G * 255 + 0.5),
                    math.floor(c.B * 255 + 0.5))
            end
            local parts = {
                fmt("%d extracted", snap.done),
            }
            if snap.failed > 0 then
                local missedFrag = ""
                if snap.missed > 0 then
                    missedFrag = fmt("<i> (%d gone before fetch)</i>",
                        snap.missed)
                end
                parts[#parts + 1] = fmt("%s%d failed</font>%s",
                    clrTag(THEME.danger), snap.failed, missedFrag)
            end
            if snap.queued > 0 then
                parts[#parts + 1] = fmt("%d in queue", snap.queued)
            end
            ctl.assetStats.Text = table.concat(parts, "  ·  ")
        end

        -- Disabled-state visual: dim the panel and clear the per-player
        -- section so it doesn't look like we're "tracking" anything when
        -- there's nothing to track.
        if ctl.assetPanel then
            ctl.assetPanel.BackgroundTransparency = assetsDisabled and 0.4 or 0
        end
        if assetsDisabled then
            ctl.assetPlayerList:ClearAllChildren()
            return  -- skip per-player rendering entirely
        end

        -- per-player rows: rebuild from sorted snapshot
        local list = ctl.assetPlayerList
        list:ClearAllChildren()
        vlist(list, 2)
        local rows = {}
        for _, ps in pairs(snap.perPlayer) do rows[#rows + 1] = ps end
        table.sort(rows, function(a, b)
            return (a.lastActivityAt or 0) > (b.lastActivityAt or 0)
        end)
        for i = 1, math.min(8, #rows) do
            local ps = rows[i]
            local pending = math.max(0, ps.total - ps.done - ps.failed)
            local icon, color
            if ps.leftAt and ps.missed > 0 then
                icon = "\xE2\x9A\xA0"; color = THEME.danger   -- ⚠
            elseif ps.leftAt then
                icon = "\xE2\x86\x90"; color = THEME.subtext  -- ←
            elseif pending == 0 and ps.failed == 0 then
                icon = "\xE2\x9C\x93"; color = THEME.success  -- ✓
            elseif pending > 0 then
                icon = "\xE2\x80\xA6"; color = THEME.accent   -- …
            else
                icon = "\xE2\x97\x8B"; color = THEME.subtext  -- ○
            end
            local row = mk("Frame", { BackgroundTransparency = 1,
                Size = UDim2.new(1, 0, 0, 14) }, list)
            mk("TextLabel", { Text = icon, Font = THEME.fontBold, TextSize = 11,
                TextColor3 = color, BackgroundTransparency = 1,
                Size = UDim2.fromOffset(14, 14),
                TextXAlignment = Enum.TextXAlignment.Left }, row)
            mk("TextLabel", { Text = ps.name,
                Font = THEME.fontReg, TextSize = 11, TextColor3 = THEME.text,
                BackgroundTransparency = 1,
                Position = UDim2.fromOffset(18, 0),
                Size = UDim2.new(0.55, -18, 1, 0),
                TextXAlignment = Enum.TextXAlignment.Left,
                TextTruncate = Enum.TextTruncate.AtEnd }, row)
            local detail
            if ps.leftAt and ps.missed > 0 then
                detail = fmt("left — %d missed", ps.missed)
            elseif ps.leftAt then
                detail = fmt("left — %d/%d", ps.done, ps.total)
            elseif pending > 0 then
                detail = fmt("%d/%d  (%d pending)", ps.done, ps.total, pending)
            else
                detail = fmt("%d/%d", ps.done, ps.total)
            end
            mk("TextLabel", { Text = detail,
                Font = THEME.fontMono, TextSize = 11, TextColor3 = THEME.subtext,
                BackgroundTransparency = 1,
                Position = UDim2.new(0.55, 0, 0, 0),
                Size = UDim2.new(0.45, 0, 1, 0),
                TextXAlignment = Enum.TextXAlignment.Right }, row)
        end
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
Indicator:refresh()  -- pick up persisted state (e.g. IR_ENABLED) on script load

-- (Stale pre-1.12 GEOM/1 mesh files — zero UVs — are now detected and
-- re-extracted per-asset at enqueue time via _geomStaleV1, using the
-- canonical _geomPath. The old listfiles-based bulk migration was removed
-- because listfiles returns paths in a format delfile silently rejects in
-- Xeno, so it deleted nothing.)

-- Asset extractor worker + watchdog. The worker drains the queue; the
-- watchdog respawns it if it goes silent (defensive — should never actually
-- need to trigger, but if it does we recover automatically).
_startExtractorWorker()
_startWatchdog()
_startEvictionScanner(rec)

-- Mark a player as "left" so the UI can show "X assets missed" for them. The
-- extractor's own fallback already tries HTTP when no live partRef remains.
rec.conns.playerLeaving = Players.PlayerRemoving:Connect(function(p)
    _markPlayerLeft(p.UserId)
end)

rec.conns.input = UserInputService.InputBegan:Connect(function(input, processed)
    -- key-bind picker captures the next key regardless of processed flag
    if UI.keyBindBtn and input.UserInputType == Enum.UserInputType.Keyboard then
        local k = UI.keyBindBtn
        local newName = input.KeyCode.Name
        rec:SetSetting(k.key, newName)
        k.btn.Text = newName
        UI.keyBindBtn = nil
        return
    end
    if input.UserInputType ~= Enum.UserInputType.Keyboard then return end
    -- Don't fire hotkeys while the user is editing a setting's TextBox.
    if UserInputService:GetFocusedTextBox() then return end
    -- We intentionally ignore the `processed` flag here: Roblox itself
    -- consumes some keys (e.g. F7 toggles built-in performance stats) and
    -- marks them processed before our handler runs, which used to silently
    -- swallow Save-Replay. The focused-TextBox check above is enough to
    -- prevent shortcuts firing while typing.
    local kc = input.KeyCode
    if kc == keyFromName(rec.cfg.HOTKEY_RECORD) then rec:Toggle()
    elseif kc == keyFromName(rec.cfg.HOTKEY_UI)     then UI:toggle()
    elseif kc == keyFromName(rec.cfg.HOTKEY_SAVE_REPLAY) then rec:SaveReplay() end
end)

-- BindToClose is server-only — calling from a client (executor) context
-- now throws on current Roblox versions. The pcall makes the call best-
-- effort: if it works (server / Studio testing), we still get the
-- graceful Stop on shutdown; if it doesn't (client executor), the rest
-- of the script load isn't broken by the throw.
pcall(function()
    game:BindToClose(function()
        if rec.session then rec:Stop() end
    end)
end)

function rec:OpenUI()   UI:setVisible(true)  end
function rec:CloseUI()  UI:setVisible(false) end
function rec:ToggleUI() UI:toggle()          end

function rec:_destroy()
    for _, c in pairs(self.conns) do pcall(function() c:Disconnect() end) end
    self.conns = {}
    if UI.gui then pcall(function() UI.gui:Destroy() end); UI.gui = nil end
    if Indicator then Indicator:destroy() end
end

notify("ROCORDER", fmt("v%s loaded. %s = UI, %s = record.", ROCORDER_VERSION,
    rec.cfg.HOTKEY_UI, rec.cfg.HOTKEY_RECORD), 5)
print(fmt("[ROCORDER] v%s ready. UI=%s record=%s saveReplay=%s",
    ROCORDER_VERSION, rec.cfg.HOTKEY_UI, rec.cfg.HOTKEY_RECORD, rec.cfg.HOTKEY_SAVE_REPLAY))
