-- ROCORDER loader for Xeno (and any executor with HttpGet + loadstring).
--
-- Paste this into your executor ONCE. Each time you re-execute it, it pulls
-- the latest rocorder.lua from GitHub and runs it — no need to copy-paste
-- the recorder again after every change.
--
-- Workflow:
--   1. Edit rocorder.lua locally
--   2. git commit && git push
--   3. Re-execute this loader in Xeno
--
-- Requires the repo to be PUBLIC (raw.githubusercontent.com refuses anonymous
-- requests for private repos).
--
-- BRANCH `voxelgun`: this loader runs the Voxel Gun recorder
-- (voxelgun/rocorder_voxelgun.lua), not the generic one. The branch must be
-- pushed for the fetch to find it. If a local copy exists in the executor
-- workspace (ROCORDER/dev/rocorder_voxelgun.lua) it is preferred, so an
-- unpushed working copy can be tested without a push.

local ROCORDER_LOADER_VERSION = "2.13.0"

local REPO_USER   = "ArtemChig"
local REPO_NAME   = "Rocorder"
local BRANCH      = "voxelgun"
local SCRIPT_PATH = "voxelgun/rocorder_voxelgun.lua"
local LOCAL_COPY  = "ROCORDER/dev/rocorder_voxelgun.lua"

-- ?t=<unix> defeats the CDN cache so we don't get a stale copy after a push.
local url = string.format(
    "https://raw.githubusercontent.com/%s/%s/%s/%s?t=%d",
    REPO_USER, REPO_NAME, BRANCH, SCRIPT_PATH, os.time()
)

local ok, body
if isfile and readfile and pcall(isfile, LOCAL_COPY) and isfile(LOCAL_COPY) then
    ok, body = pcall(readfile, LOCAL_COPY)
    url = LOCAL_COPY .. " (local copy)"
else
    ok, body = pcall(game.HttpGet, game, url, true)
end
if not ok then
    warn("[ROCORDER loader] HttpGet failed:", body)
    return
end
if type(body) ~= "string" or #body == 0 then
    warn("[ROCORDER loader] Empty response from GitHub. URL:", url)
    return
end
-- GitHub returns a plain-text "404: Not Found" body for missing paths.
if body:sub(1, 3) == "404" then
    warn("[ROCORDER loader] 404 from GitHub. Is the repo public and the path right?")
    warn("                  URL:", url)
    return
end

local fn, err = loadstring(body, "=" .. SCRIPT_PATH)
if not fn then
    warn("[ROCORDER loader] loadstring failed:", err)
    return
end

print(string.format("[ROCORDER loader v%s] Fetched %d bytes from %s, running...",
    ROCORDER_LOADER_VERSION, #body, url))

local runOk, runErr = pcall(fn)
if not runOk then
    warn("[ROCORDER loader] Recorder errored on load:", runErr)
end
