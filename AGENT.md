# AGENT.md — GoldenEngine

This file is for AI coding agents working on **GoldenEngine**, a total-conversion
mod for *King Arthur's Gold* (KAG, build 4762). The mod is an AngelScript game
framework, not a KAG gamemode. Vanilla KAG content, maps, blobs, HUD and gameplay
are deliberately disabled.

Read this before changing code. It records the architecture, the KAG platform
rules that are easy to get wrong, and how to run and verify the mod.

---

## 1. Project layout

```
GoldenEngine/
  Internal/          KAG bootstrap + CRules.cfg. Loads Engine/Engine.as first.
                     Treat as the "operating system" layer; change only when
                     KAG bootstrap behavior really needs changing.
  Engine/            Reusable framework: maths, entities, networking, physics,
                     rendering, shaders, camera, debug helpers. Nothing in here
                     may know about a concrete game's models or world.
    AssetLibrary.as  Asset path helpers + data-driven shader manifest loader.
    SelfTest.as      Deterministic engine regression checks run on server start.
  Game/              The concrete game. Main.as is the entry point.
    Main.as          Entry point; only includes DemoGame.as and StartGame().
    DemoGame.as      DemoGame : Game. Composition root for demo behavior.
    PlayerInput.as   First-person input sampling / focus / mouse capture.
    PredictionHistory.as  Client input-history buffer for reconciliation.
    LevelLoader.as   ConfigFile level parser (boxes, triggers, props, spawns).
    DemoWorld.as     Applies level physics + spawns level entities; hardcoded fallback.
    Projectiles.as   Demo projectile spawning / fire-edge handling.
    DemoHUD.as       Demo debug overlay.
    Assets.cfg       Data-only shader manifest.
    Maps/arena.cfg   Default demo arena description.
    Shaders/         Game GLSL sources compiled by Render::CompileShader.
    Entities/        PlayerEntity, PropEntity, SpinnerEntity, ProjectileEntity,
                     SkyboxEntity, GroundEntity.
  Python/            OUTSIDE this repo, at <KAG>/Python. Launchers.
  screen.png         Debug screenshot; ignored by git.
```

Important: **the KAG install directory and the mod directory are different**.
Python launchers and KAG logs live in the KAG install, not in this repo.

```
<KAG> = D:\SteamLibrary\steamapps\common\King Arthur's Gold
<MOD> = <KAG>\Mods\GoldenEngine
```

`Internal/CRules.cfg` points KAG's `scripts` at `Engine.as`. `Internal/Default`
contains startup helpers (`DefaultStart.as`, `AutoRebuild.as`, loaders). The mod
does not use the KAG map or vanilla rules.

The API reference is the KAG Manual:

```
<KAG>\Manual
```

There is no online documentation for most KAG AngelScript classes; the Manual's
function/class names are the source of truth. Use it instead of guessing.

---

## 2. Build, run, verify

There is no compiler step you invoke directly: KAG compiles the scripts when it
starts. A "build" means launching a KAG process and reading its log/window.

### Launch helpers

Use the Python helpers in `<KAG>\Python`:

```powershell
# Dedicated server
python "$KAG\Python\run_server.py" --kill

# Localhost: server and client in ONE KAG process/context
python "$KAG\Python\run_localhost.py" --kill

# Remote client; Steam must be running and logged in
python "$KAG\Python\run_client.py" 127.0.0.1:50301 --kill
```

Useful flags:

- `--no-follow` — start and return immediately; prints the log path.
- `--no-console` — do not create the separate KAG console window.
- `--kill` — kill existing `KAG.exe` processes first. This kills **all** KAG
  instances, including a server you wanted to keep.
- `--password` — only for `run_client.py`.

Default server port is `50301`.

### Reading results

KAG writes logs to:

```
<KAG>\Logs\console-*.txt
```

Latest log:

```powershell
$log = Get-ChildItem "$KAG\Logs\console-*.txt" |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
Get-Content $log.FullName -Tail 80
```

Healthy server/localhost prints:

```text
[GE] EntityManager.Attach factory=ok
[GE] Game.Init factory=ok
[GE] self-test 11/11 passed
[GE] role=server server=1 client=0 schema=... entity_types=...
[GE] server ready, schema=...
```

Remote client also prints:

```text
[GE] welcomed by server, netid=... entities=... schema=...
[GE] baseline complete
```

Startup is slow (often 20–25 seconds; large KAG data load). A zero-byte log or
black window at 10 seconds does **not** mean a script failure. Wait and capture
the window before concluding anything.

Other practical notes:

- Do not maximize the KAG window. Capture only the KAG window rect, not the
  whole desktop.
- `run_client.py` cannot log in to Steam from the command line. If Steam is not
  signed in, KAG sits at the login menu and never loads the mod.
- Do not leave `KAG.exe` running after a test. Check:

```powershell
Get-Process KAG -ErrorAction SilentlyContinue
Get-Process KAG -ErrorAction SilentlyContinue | Stop-Process -Force
```

### Verification checklist

1. **Compile**: run `run_server.py --no-follow`, wait ~7 s, tail the log. Look
   for `[GE] ... ready` and no AngelScript error at the top of the log.
2. **Localhost**: run `run_localhost.py --no-follow`, wait ~22–25 s, capture the
   KAG window. Verify the HUD tick increments and the demo scene renders.
3. **Remote**: start the dedicated server, then `run_client.py`. Confirm
   `welcomed by server`; move, jump, fire; check both windows.
4. **Prediction**: on a remote client, local movement should respond
   immediately; other players should interpolate. Localhost does not exercise
   prediction because it is authoritative in the same context.
5. **Cleanup**: kill all KAG processes.

When reporting a test, say what was actually observed. Localhost success does not
prove the remote-client path.

---

## 3. Engine architecture

### 3.1 Entry and lifecycle

`Engine/Engine.as` is loaded first. It owns only engine lifetime:

```angelscript
#include "Maths/Maths.as"
#include "Physics.as"
#include "Debug.as"
#include "Shader.as"
#include "AssetLibrary.as"
#include "RenderUtil.as"

#include "NetProtocol.as"
#include "NetCommon.as"
#include "NetField.as"
#include "SelfTest.as"

#include "Entity.as"
#include "Camera.as"
#include "Game.as"

#include "NetServer.as"
#include "NetClient.as"
#include "Networking.as"

#include "Main.as" // game-specific
```

Include order matters: types must exist before use. Includes resolve by
**basename** across mod folders, so avoid duplicate filenames such as two
`Main.as` or two `Entity.as` files.

Lifecycle:

- `onInit`: on servers run `RunEngineSelfTests()` first; store the render script
  id; call `onReload`; on servers create a dummy blob
  (`server_CreateBlob("blob")`) to avoid KAG's "Connecting..." overlay.
- `onReload`: `StartGame()`, `game.Init()`, `NetworkAttach(game)`. On clients,
  create `g_shaders`, call `game.RegisterAssetCallbacks(g_shaders)`, load
  `Game/Assets.cfg` via `LoadShaderManifest` (falling back to the unlit shader),
  then register the render callback.
- `onTick`: `game.Tick()`, then `GetNetwork().PostTick()`.
- `Render(id)`: `game.Render(GetNetwork().GetRenderTick())`.
- `ShowTeamMenu` is deliberately empty; do not re-enable vanilla UI.

KAG runs `onTick` at a **fixed 30 Hz**. Rendering runs independently. Never
integrate gameplay with wall-clock delta time. Simulation advances one fixed
step per tick; rendering interpolates with the render tick.

### 3.2 Game layer

`Engine/Game.as` defines `Game : EntityFactory`, the base class a concrete game
derives from. `Game/Main.as` is the thin entry point; `Game/DemoGame.as` defines
`DemoGame : Game`, while input, world setup, projectiles, prediction history and
the debug HUD live in their own `Game/*.as` helper files.

Overridable parts:

```angelscript
void RegisterEntities(EntityRegistry@ registry)
void OnInit()
void RegisterAssetCallbacks(ShaderLibrary@ shaders)  // client, before manifest load
void UpdateLocalInput()
void PredictLocalPlayer()          // remote client only
bool GetPlayerState(u16 netid, u32 &out seq, Vec3f &out position,
    Vec3f &out velocity, bool &out grounded) // server, generic prediction state
void WritePlayerState(u16 netid, CBitStream@ stream) // game-owned packet tail
void ReadPlayerState(CBitStream@ stream)
void OnLocalState(u32 seq, Vec3f position, Vec3f velocity, bool grounded) // remote client
void OnClientReset()               // welcome/resync
void ResetPlayerInput(u16 netid)   // server resync
void TickClient()
void TickServer()                  // default: entities.Tick()
void OnPlayerJoinServer(CPlayer@)
void OnPlayerLeaveServer(CPlayer@)
void Render(float render_tick)
Entity@ Create(u16 type)           // entity factory
```

`Game::Tick()` order is intentional:

```text
tick_counter++
if client: sample local input
           if not server: assign seq, PredictLocalPlayer()
if server: entities.BeginServerTick(); TickServer()
if client: TickClient()
```

Localhost is `isServer() && isClient()`, so it is authoritative and does **not**
run prediction. `GetLocalRenderTick()` is `tick_counter - 1 + InterpFactor()`.

The per-tick correction packet is engine-generic (sequence, position, vertical
velocity, grounded). Games append their own state through
`WritePlayerState(netid, stream)` on the server and consume it through
`ReadPlayerState(stream)` on the client. `DemoGame` uses this for health,
alive, kills and deaths; do not put game-specific fields back into the engine
packet format.

### 3.3 Entity system

`Engine/Entity.as` contains:

- `Entity` — base class with `id`, `type`, `owner_netid`, `dead`, `remote`,
  `predicted`, and `NetField` fields for `position`, `rotation` (Euler Vec3f),
  `scale`, `display_name`, `created_tick`.
- Typed `NetField` classes (`NetU8`, `NetU16`, `NetU32`, `NetF32`, `NetBool`,
  `NetString`, `NetVec3`) and `EntityField` metadata.
- `EntityRegistry` — registers type id, name and schema hash.
- `EntityManager` — 60,000-slot id table, factory creation, snapshot/baseline
  read/write, interpolation.

Entities are network-synchronized only if their fields are registered with
`AddField(...)`. The registry schema hash is sent during the handshake; server
and client must agree. Entities such as the demo props and spinner are static
world objects created on the server; clients receive them in the baseline.

IDs are `u16`; `GE_NULL_ID == 0xFFFF`. `EntityManager` exposes `Create`, `Add`,
`Remove`, `Get`, `Exists`, `GetFirstOfType`, `Reset`, `BeginServerTick`, `Tick`,
`RenderBackground`, `Render`, `ReadBaseline`, `ReadSnapshot`, `SendSnapshot`.

Entities with `IsBackground() == true` render before the world depth pass. The
skybox uses this so it can live in the normal entity list without covering the
ground.

Rules:

- Do not mutate entity state in `Render`; render only reads interpolated state.
- `TickServer` is authoritative simulation.
- Client entities are replicas; except for the locally predicted player, do not
  simulate gameplay on them.
- Adding/removing fields changes the schema hash; both sides must run the same
  code. Bump `GE_PROTOCOL_VERSION` in `NetProtocol.as` for wire-incompatible
  changes.

### 3.4 Networking

`Engine/Networking.as` is a thin facade. `Network` owns:

- `NetworkServer server` — authoritative side.
- `NetworkClient client` — remote client only.

On localhost there is **no** `NetworkClient`: one script context is both server
and client, the local player is simulated directly. `Network::Attach` uses
`if (isServer()) ... else if (isClient()) ...`.

Protocol constants and command ids are in `Engine/NetProtocol.as`:

- `GE_PROTOCOL_VERSION = 8`
- `GE_SNAPSHOT_HZ = 30`
- commands registered through `CRules::addCommandID` with `ge_*` names
- `GE_MAX_PACKET_BITS`, baseline/snapshot chunk sizes

Flow:

```text
client hello (protocol, schema, netid)
server reject (schema, protocol, reason) if protocol/schema mismatch
server welcome (schema, protocol, tick, netid, entity count)
client ack
server baseline chunks
server baseline_done
client snapshot_ack
server snapshots (30 Hz, while baseline is acked)
client input packets (seq + InputState)
server input_state packets (authoritative seq/position/velocity/grounded + game-owned tail)
game-owned state tail currently health/alive/kills/deaths (DemoGame)
```

Command dispatch is directional. Client→server uses
`getRules().SendCommand(id, stream)`. Server→client uses
`getRules().SendCommand(id, stream, player)` or `SendCommand(id, stream, true)`
for all. Do not assume a command executes in the sender's own context.

Remote-client prediction:

- Client samples `local_input`, assigns `local_input.seq`, calls
  `PredictLocalPlayer()`.
- Inputs are stored in game history.
- Server echoes authoritative state with the last processed seq.
- Client drops acknowledged history and replays pending inputs from the
  authoritative state.
- On welcome/resync, `OnClientReset()` clears history.

The local player's entity must be excluded from client snapshot writes; the
client owns its predicted transform. Do not reintroduce the old bug where every
owned entity was skipped.

Late join / teardown behavior:

- A client retries `hello` every 60 ticks until welcomed. The server validates
  the client's protocol/schema before creating a peer and sends `reject` on
  mismatch.
- A duplicate hello for a peer that is already welcomed and baseline-complete
  is ignored. A waiting client is re-welcomed after a timeout.
- A peer that stops acknowledging snapshots is re-baselined by `SendWelcome`
  after the timeout/grace window.
- `onPlayerLeave` removes the peer and calls `OnPlayerLeaveServer`, where
  `DemoGame` removes that player's entity. The next snapshot tells clients to
  remove it.
- A rejected or protocol-mismatched client sets `fatal` and stops sending input.

### 3.5 Physics

`Engine/Physics.as` is a fixed-step 3D AABB physics core shared by gameplay,
prediction and tooling.

Types and layers:

- `PhysicsBox` — static box with a `layer` bit flag and stable `id`.
- `PhysicsHit` — `hit`, `t`, `distance`, `point`, `normal`, `box_id`.
- `PhysicsBody` — optional dynamic AABB body (`position`, `velocity`,
  `half_extents`, `gravity_scale`, `layer`, `mask`, `dynamic`, `active`,
  `grounded`).
- `PHYS_LAYER_WORLD = 1`, `PHYS_LAYER_ACTOR = 2`, `PHYS_LAYER_TRIGGER = 4`,
  `PHYS_LAYER_ALL = 0xFFFF`.

`PhysicsWorld` API:

- `AddBox(AABB, u16 layer = PHYS_LAYER_WORLD) -> int id`, `RemoveBox(id)`,
  `BoxCount()`, `Clear()`.
- Static boxes are kept sorted by `min.x`; queries use that as a
  sweep-and-prune broadphase before exact AABB/slab tests.
- `RayAABB(start, end, box, t, normal)` — standalone segment-vs-AABB slab test.
- `Raycast(start, end, layer_mask)` — returns a `PhysicsHit` (never null).
- `SweepAABB(start, end, half_extents, layer_mask)` — swept AABB/expanded-box
  test.
- `QueryAABB(bounds, layer_mask) -> int[] ids`, `OverlapAABB(bounds, box_id,
  layer_mask)`.
- `PointBlocked(point, layer_mask)` — cheap hitscan/projectile test.
- `MoveActor(position, velocity, half_extents, dt, layer_mask)` — vertical then
  horizontal resolution, returns `PhysicsMoveResult`.
- `AddBody(...)`, `RemoveBody(body)`, `Step(dt)` — integrate dynamic bodies
  with gravity + `MoveActor`, then basic smallest-axis body-vs-body pushing.

The implicit `y <= 0` floor is part of the world layer. The demo loads the same
static boxes/triggers on both sides from `Game/Maps/arena.cfg` through
`LevelLoader`/`DemoWorld`, so client prediction collides with the same world;
the hardcoded fallback is only used when the map is missing. `PlayerEntity`
uses `MoveActor(..., PHYS_LAYER_WORLD)`; `ProjectileEntity` and `Combat.as` use
`Raycast`/`RayAABB`.

Static boxes with `PHYS_LAYER_TRIGGER` are trigger volumes queried by game code
via `QueryAABB`/`OverlapAABB`; actors whose mask only includes the world layer
ignore them. This is still AABB-only: no rotated boxes, restitution, friction,
constrained joints or full rigid-body dynamics. Treat it as a foundation.

### 3.6 Rendering

`Engine/RenderUtil.as` owns cached `SMesh` unit cubes and the draw helper.

```angelscript
// Generic engine primitives. Models and their meshes belong to game entities.
void DrawMesh(SMesh@ mesh, Vec3f center, Vec3f size,
              float yaw = 0.0f, SColor color = SColor(0xffffffff));
void DrawCube(Vec3f center, Vec3f size,
              float yaw = 0.0f, SColor color = SColor(0xffffffff));
void DrawDebugCube(Vec3f center, Vec3f size);
```

`DrawCube` is the shared `default.png`, uv-tile-1 unit cube for simple game
entities. `DrawMesh` is the general path for a game-owned cached `SMesh`.
`DrawDebugCube` is the engine wireframe helper used by `Debug::DrawAABB`.

The demo world models are game-side:

- `Game/Entities/GroundEntity.as` owns its 400×400×1 ground mesh
  (`uv_tile = 100`, `default.png`).
- `Game/Entities/PlayerEntity.as`
- `Game/Entities/PropEntity.as`
- `Game/Entities/SpinnerEntity.as`
- `Game/Entities/ProjectileEntity.as`
- `Game/Entities/SkyboxEntity.as`

Current material recipe (verified working):

```angelscript
material.SetFlag(SMaterial::COLOR_MASK, true);
material.SetAmbientColour(color);
material.SetDiffuseColor(color);
material.SetEmissiveColor(color);
material.SetFlag(SMaterial::LIGHTING, true);
material.SetFlag(SMaterial::TEXTURE_WRAP, false);
material.SetFlag(SMaterial::USE_MIP_MAPS, true);
```

Consequences:

- **Coloring is material-based**, not vertex-color-based. Vertices stay white
  and textured; `DrawCube` sets the shared mesh material color per draw. This is
  what allows one cached mesh to be drawn in different colors.
- `SetDiffuseColor` alone does not tint here. `LIGHTING` + `SetEmissiveColor`
  is the working path.
- Mipmaps are on. Bilinear filtering is intentionally **off**; the user prefers
  the pixelated look. Do not turn it back on without being asked.
- The ground is now `Game/Entities/GroundEntity.as` (type id 5), a networked
  visual entity with a 400×1×400 cached mesh at y = -0.5 and `uv_tile = 100`.
  Physics still uses the static `PhysicsWorld` box at y = 0.

Matrix rule (important KAG API behavior):

```angelscript
Matrix::MakeIdentity(model);
Matrix::MakeIdentity(scale);
Matrix::SetScale(scale, sx, sy, sz);
Matrix::MakeIdentity(rotation);
Matrix::SetRotationDegrees(rotation, rx, ry, rz);
Matrix::Multiply(scale, rotation, model); // NOT SetScale then SetRotation
Matrix::SetTranslation(model, x, y, z);
```

`SetScale` and `SetRotationDegrees` each reset the matrix; they cannot both be
applied directly to the same matrix. Build separate matrices and multiply.

#### Shaders

KAG's shader path is `Render::CompileShader` + `SMaterial::SetShader`; it is
unrelated to the older `Driver` shader API. `Engine/Shader.as` wraps it:

```angelscript
Render::Shader@ Render::CompileShader(
    const string&in vertexShaderPath,
    const string&in fragmentShaderPath,
    SMaterial::MType baseType,
    Render::UniformCallback@ callback,
    any@ userData = null);

// callback signature
void MyUniforms(Render::Uniforms&in fragment,
                Render::Uniforms&in vertex,
                any@ userData);
```

`ShaderProgram` owns one compiled handle; `ShaderLibrary` compiles by name and
looks programs up by name. `g_shaders` is created only on clients; it is `null`
on dedicated servers. `Game::GetShaders()` exposes it to game code.

Current pipeline:

- `Game/Shaders/unlit.vert` / `unlit.frag` are the default cube program.
- `Game/Assets.cfg` is the data-only shader manifest. It currently declares
  `unlit` with `callback=tint`; `DemoGame::RegisterAssetCallbacks` compiles the
  game-specific `skybox` program before the manifest loads.
- Vertex shaders use the fixed-function compatibility layout:
  `gl_ModelViewProjectionMatrix`, `gl_Vertex`, `gl_MultiTexCoord0`,
  `gl_TexCoord[0]`, `gl_Color`. Do **not** add `#version`.
- Fragment shader samples `baseMap` and multiplies by `uTint`.
- `DrawCube` sets `g_shader_tint` from its `color` argument immediately before
  drawing. `ShaderTintCallback` pushes that to the `uTint` uniform.
- Shader assignment happens in `BuildCubeMesh` **before** `mesh.BuildMesh()`;
  this is the verified working order.
- If compilation fails the program is invalid, `EnsureCubeMeshes` falls back to
  the fixed-function material path, and a red `[GE] shader '...' failed`
  message is printed.
- `Game/Shaders/skybox.vert` / `skybox.frag` draw `Game/SkyBox.png` and add a small
  multi-tap bloom around bright sky pixels (the sun). This is a skybox-only
  shader effect, not a full-screen HDR postprocess.

Skybox details:

- `Game/SkyBox.png` is a 4×3 cube cross; each face is 512×512, the middle row
  is the horizon strip, `+Y` is centered above and `-Y` below.
- All skybox rendering lives in `Game/Entities/SkyboxEntity.as`. It builds one
  cached `SMesh`, compiles/owns the `skybox` shader, and sets its own transform:
  model identity plus yaw, camera view matrix with `[12]/[13]/[14]` translation
  cleared, and the world projection. That makes the box direction-only /
  infinite rather than a box around the level.
- The skybox is the game entity `Game/Entities/SkyboxEntity.as` (type id 4). It
  replicates `bloom_radius`, `bloom_threshold`, `bloom_strength` as `NetF32`
  fields; `TickServer` animates bloom strength and `Render` reads the fields.
- Script access:
  ```angelscript
  SkyboxEntity@ sky = cast<SkyboxEntity>(entities.GetFirstOfType(4));
  if (sky !is null) {
      sky.SetBloom(0.008f, 0.55f, 1.2f);
      sky.SetBloomStrength(2.0f);
      float r = sky.GetBloomRadius();
  }
  ```
  On the server, field changes replicate in the next snapshot. On a client they
  are read-only by convention (the server owns the values).
- `SkyboxEntity::Render` sets `Render::SetZBuffer(false, false)` itself. The
  engine's `RenderBackground` pass calls it before world geometry; then
  `DemoGame::Render` restores the world transform, Z state and `ClearZ()`.
- Top and bottom faces use their natural rows: `+Y` is the top row, `-Y` is the
  bottom row. The user fixed the face orientation by changing both the vertex
  order and the UVs; keep that mapping when editing the cross layout and test
  from several yaw/pitch angles for seams.
- `skybox.frag` still supports a per-face brightness boost through vertex color
  alpha (`0` = 3×), but the current faces are white/alpha 1, so it is neutral.
  If the cross texture's face exposure is changed, this hook is available.

Shader sources are resolved through `AssetShaderPath(file)`, which returns
`"../Game/Shaders/" + file` relative to KAG's shader search root. The game's
sources live in `Game/Shaders/`; compile with the returned vertex/fragment
paths. Do not hard-code absolute OS paths. Shader changes require a KAG restart
(the library caches compiled programs for the session).

### 3.7 Camera and controls

`Engine/Camera.as` stores position and Euler angles, and builds the view matrix.
`DemoGame` does first-person mouse look.

KAG notes:

- Do not call `getControls().setCameraLock(true)` for FPS look; it fights the
  engine camera. Leave camera lock off and drive our own camera.
- Re-centering the Windows cursor each render frame and reading relative mouse
  movement works, but it requires focus and cannot warp outside an unfocused
  window. Clear held input when focus is lost.
- `getInterpolationFactor()` is available and is used for render interpolation.

### 3.8 Level data

`Game/LevelLoader.as` reads `ConfigFile` key/value maps and produces a
`LevelData` containing generic `LevelObject`s plus spawn points. The demo map
is `Game/Maps/arena.cfg`.

Supported keys:

```text
box_count=N
boxN_min=x,y,z
boxN_max=x,y,z
boxN_layer=1              # optional, defaults to PHYS_LAYER_WORLD
trigger_count=N
triggerN_min=x,y,z
triggerN_max=x,y,z
prop_count=N
propN_pos=x,y,z
propN_name=name           # optional
spinner_count=N
spinnerN_pos=x,y,z
spawn_count=N
spawnN_pos=x,y,z
```

`DemoGame::OnInit` loads the map on both sides, applies static boxes/triggers,
then only the server spawns entities and uses the spawn points. If the file is
missing/malformed, `DemoWorld` falls back to the old hardcoded arena. Player
movement masks to `PHYS_LAYER_WORLD`, so trigger volumes do not block actors.
Keep the map file and `DemoWorld` fallback layout in sync when changing the
default arena.

### 3.9 Assets and shaders

`Engine/AssetLibrary.as` owns asset path helpers and the shader manifest:

- `AssetTexturePath(file)` → `"Game/" + file` (use for game textures in
  `SMaterial::AddTexture`; e.g. `SkyBox.png`).
- `AssetShaderPath(file)` → `"../Game/Shaders/" + file` (relative to KAG's
  shader search root).
- `LoadShaderManifest("Game/Assets.cfg")` compiles data-only shader entries
  into `g_shaders`. Manifest keys are `shader_count`, `shaderN_name`,
  `shaderN_vertex`, `shaderN_fragment`, `shaderN_base` (`solid`/`lightmap`),
  `shaderN_callback` (`tint`/`none`).
- Game-specific shader callbacks are compiled in
  `DemoGame::RegisterAssetCallbacks(ShaderLibrary@)` (called by the engine
  before the manifest; currently registers the skybox shader). Do not add
  engine hardcoded calls to game callback functions.
- Shader source layout and legacy GLSL rules are described in 3.6. Texture
  assets are referenced by path; meshes are cached `SMesh` objects built by
  `RenderUtil`/game code rather than loaded through a model importer.

### 3.10 Engine self-tests

`Engine/SelfTest.as` runs deterministic checks on every server startup and logs
one line:

```text
[GE] self-test 11/11 passed
```

The checks cover physics layers, ground blocking, ray/sweep/overlap queries,
layer filtering, `MoveActor` landing/stopping, dynamic body settling and
`InputState` serialization. Failures print `[GE] self-test FAIL: ...`. Add a
check here when changing engine primitives; do not put world/game-specific
assertions in the engine suite.

---

## 4. KAG/AngelScript gotchas

These have all caused real bugs in this repo.

1. **Localhost is one context.**
   `isServer() == true` and `isClient() == true`, and there is one set of globals.
   There is no second "server context" and no `NetworkClient` on localhost.
   `getLocalPlayer()` is valid and authoritative there.

2. **Fixed 30 Hz tick, no delta time.**
   Do not add `float dt` parameters to tick logic or use
   `getRenderExactDeltaTime()` for gameplay. Use a fixed step:
   `1.0f / float(getTicksASecond())`, or the game tick counter. Render uses the
   render tick/interpolation factor only.

3. **Matrix setters reset.**
   See the matrix rule above.

4. **Material color needs lighting + emissive.**
   See the material recipe above.

5. **`SColor` has getters, not `.r/.g/.b/.a` fields.**
   Use `color.getRed()`, `getGreen()`, `getBlue()`, `getAlpha()` (each 0–255).
   Writing `color.r` is a compile error. In this mod a compile error after
   `onInit` can leave a black window with no HUD, so read the log before
   debugging rendering.

6. **Shader callbacks must use the exact callback type.**
   `Render::Uniforms` is a value type: parameters are `Render::Uniforms&in`, not
   `Render::Uniforms@`. `SetFloat`/`SetInt`/`SetFloatArray`/`SetIntArray` return
   `Uniforms&` and can be chained. A program with a callback is safe to attach
   only after it compiled successfully.

7. **Command routing is directional.**
   Server and client command ids come from `CRules::addCommandID`. Register names
   in the same order on both sides. Use the returned ids, not hard-coded bytes.

8. **`CBitStream` has no raw bit read/write.**
   It has `write_u8/u16/u32/f32/bool/string/Vec2f`, `saferead_*`, and
   `writeBitStream`. `overwrite_at_bit_u8/u16` takes a **bit** index, not a byte
   index. Use `getBitsUsed`, `getBytesUsed`, `ResetBitIndex`, `SetBitIndex`.

9. **Rotation is Euler.**
   `Transform.rotation` is `Vec3f`, not `Quaternion`. Use Euler Y for yaw.
   `Quaternion` exists and has `toEuler(Vec3f&out)` / `getMatrix()` if needed.

10. **KAG arrays/strings.**
   Use KAG Manual APIs (`size()`, `push_back`, `resize`, `getHash`, etc.). Do not
   assume C++ standard-library behavior.

11. **`Render::addScript`/`RemoveScript`.**
   Register only on clients, store the returned id in a rules variable, and
   remove the old id on reload. Never register twice per reload.

12. **No vanilla content.**
    Do not load KAG maps, spawn KAG blobs/objects, or enable vanilla HUD/menus.
    The dummy blob in `onInit` exists only to avoid a KAG overlay; it is not
    gameplay.

13. **Logs can lie early.**
    A zero-byte log, black window, or missing `[GE]` before ~20 s usually means
    KAG is still loading, not that the mod failed.

14. **Do not leave test processes behind.**
    The user tests manually. Kill KAG after automated verification.

---

## 5. Working conventions

- **Read the Manual before inventing an API.** Guessing KAG functions wastes
  cycles; the Manual is local and authoritative.
- **Keep `Internal/` untouched** unless the change is specifically about KAG
  bootstrap/startup. It is the fragile compatibility layer.
- **Keep the engine/game boundary clean.** This repo is a framework. Reusable
  systems belong in `Engine/`; concrete models, world objects, shaders, textures
  and demo content belong in `Game/`. Do not add gameplay, content, or demo
  features unless the user asks.
- **Keep public APIs stable.** If an entity/network schema changes, both sides
  must change together; bump the protocol version for wire changes.
- **Use `Print(..., PrintColor::...)` with `[GE]` prefix** for operational
  messages. Avoid per-frame spam.
- **Commit in focused steps.** Check `git status` and `git diff` first. Current
  branch: `thanks-ai`. Do not commit `screen.png` or logs.
- **Run the server-compile test after script changes**, then localhost, then
  remote if the change is network-related. Report exactly what was verified.
- **Do not claim multiplayer works from a localhost test.** Localhost bypasses
  the client path by design.
- **Keep notes current.** If you change architecture, update this file.

---

## 6. Current state

Working and user-verified:

- localhost game loop, first-person camera and input
- dedicated server + 1–2 remote clients
- entity baseline/snapshot replication
- remote-client movement prediction/reconciliation
- projectile replication
- simple AABB physics, jumping, standing on props
- physics v2: collision layers, X-axis sweep-and-prune broadphase, `RayAABB`,
  `Raycast`, `SweepAABB`, `QueryAABB`/`OverlapAABB`, dynamic `PhysicsBody`
  stepping and trigger-layer query support
- combat: projectile swept hit tests, target health/damage, death/respawn,
  kills/deaths score replicated to the HUD
- networking hardening: protocol 8 hello carries protocol/schema/netid, server
  rejects mismatches, duplicate/retried hello is handled, late join/resync
  re-baselines, player leave removes the peer/entity, and prediction correction
  packets carry only engine kinematics plus a game-owned state tail
- data-driven demo arena loaded from `Game/Maps/arena.cfg` (static boxes,
  trigger volumes, props, spinner, spawn points) with a hardcoded fallback
- asset manifest `Game/Assets.cfg` for data-only shader programs and
  `AssetTexturePath`/`AssetShaderPath` helpers; game-specific shader callbacks
  are registered by the game before manifest load
- textured, material-colored cached `SMesh` cubes
- GLSL shader library (`Engine/Shader.as`, `Game/Shaders/unlit.*`) applied to
  cube materials, with a per-draw `uTint` uniform callback
- deterministic engine self-test suite runs on server start (`Engine/SelfTest.as`)
- `Game/SkyBox.png` cube-cross skybox with a shader bloom around the sun; all
  skybox code is in `Game/Entities/SkyboxEntity.as`
- skybox is a real networked entity (`SkyboxEntity`, type 4) with replicated
  bloom radius/threshold/strength and script-facing setters/getters
- ground is a networked game entity (`GroundEntity`, type 5)
- player movement uses ground/air acceleration and deceleration, variable jump
  height (hold Space for a higher jump, release to cut upward velocity), view
  bobbing driven by horizontal speed, and a strafing camera roll. Prediction
  state carries full velocity; the game state tail also carries the held jump
  bit so client replay matches the server's variable jump.
- no vanilla map/HUD/gameplay

Known limitations / likely next work:

- Physics has no rotated boxes, restitution, friction, joints or full
  rigid-body dynamics; body-vs-body pushing is basic.
- Level content is a single static arena loaded from `Game/Maps/arena.cfg`; there
  is no streaming, chunking, editor or world-save format.
- Networking uses KAG commands; packet size and command reliability are bounded
  by KAG.
- Dedicated-server deployment and reconnection/resync edge cases are lightly
  tested; the engine self-tests cover physics/serialization primitives, not
  full multi-process multiplayer.
- No game modes, inventory, audio, or UI beyond a tiny HUD.
- Bloom is a skybox shader ring blur only; there is no scene render target,
  HDR pass, or general post-processing pipeline yet.

When in doubt, make the smallest change that proves or fixes one behavior, run
the relevant server/localhost/remote check, and leave the repo clean.
