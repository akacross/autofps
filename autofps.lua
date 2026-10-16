-- SPDX-License-Identifier: GPL-3.0-or-later
script_name("autofps")
script_description("Per-activity FPS limiter: separate caps for on foot, driving, flying, boating, swimming and aiming.")
script_version("0.5.5")
script_authors("akacross")
script_url("https://gitlab.com/akacross/autofps")

-- Profiler first (akacross.perf): it has to see every wait() and event handler
-- this script registers. Inert until /perf turns it on for every mod at once.
do local ok, perf = pcall(require, 'akacross.perf'); if ok then perf.setup{env = getfenv(1)} end end

-- ---------------------------------------------------------------------------
-- Script information
-- ---------------------------------------------------------------------------
local thisScriptRef = thisScript()
local scriptName    = thisScriptRef.name
local scriptVersion = thisScriptRef.version
local shortName     = "afps"
local MOD_ID        = 'autofps'
local REPO_URL      = 'https://gitlab.com/akacross/autofps'
local RELEASE_REF   = 'v' .. scriptVersion

-- Exit gate. Set true in onScriptTerminate so the OnFrame draw callback stops
-- before the D3D teardown. docs/CRASH_ANALYSIS.md step 0 (the #7/#8/#9 family):
-- the fault fires on a plain /q quit, drawing into a device that is being
-- released, so a renderer that keeps running through teardown is the exposure.
-- carbCrosshair.lua:824 is the reference implementation.
local terminating = false

-- ---------------------------------------------------------------------------
-- Dependencies
-- ---------------------------------------------------------------------------
-- Every module is pcall'd, and a missing *required* one aborts the script with
-- one readable line instead of letting the first field access on a nil module
-- blow up somewhere far from the cause.
--
-- 'moonloader' is loaded purely for its side effect: it copies the VK_* virtual
-- key constants into _G (lib/moonloader.lua).
--
-- `windows.message` and `encoding` are NOT here any more: the first was only
-- ever read by the hand-rolled Escape handler that akacross.window replaced,
-- and the second only by a `u8` that nothing called once the window title
-- stopped being rebuilt per mode.
local DEPENDENCIES = {
    {name = 'moonloader',        var = 'moonloader'},
    {name = 'ffi',               var = 'ffi'},
    {name = 'memory',            var = 'memory'},
    {name = 'bit',               var = 'bit'},
    {name = 'akacross.mimgui',            var = 'imgui'},
    {name = 'akacross.cursor',   var = 'cursorM'},
    {name = 'akacross.notifications', var = 'notification'},
    {name = 'akacross.log', var = 'logM'},
    {name = 'akacross.commands', var = 'cmdM'},   -- chat commands, handed back on terminate
    {name = 'autofps.pacing',       var = 'pacingM'},   -- signatures, modes and caps (host-tested)
    {name = 'akacross.config', var = 'configM'},
    {name = 'akacross.style',    var = 'styleM'},
    {name = 'akacross.window',   var = 'windowM'},
    {name = 'akacross.scale',    var = 'scaleM'},
    {name = 'akacross.imgui_funcs', var = 'imguiF'},
    {name = 'akacross.ui',       var = 'uiM'},
    {name = 'akacross.font_atlas', var = 'fontAtlasM'},
    {name = 'akacross.interface', var = 'interfaceM'},
    {name = 'akacross.app',      var = 'appM'},
    {name = 'akacross.updater',       var = 'updaterM'},   -- the release flow (UI-free)
    {name = 'akacross.update_ui',     var = 'updateUiM'},   -- its banner, section and window
    {name = 'akacross.hotkeys',  var = 'hotkeysM'},   -- the bind set (editor: akacross.keybinds)
}

-- Self-heal list: every file of the release closure that is ours to serve,
-- fetched by deps when absent (lib/akacross/test/entry_check.lua checks it is
-- complete). Third-party libraries are not ours to redistribute and stay out.
-- Not DEPENDENCIES, whose order is the require sequence.
local OWN_FILES = {
    'akacross/cursor.lua', 'akacross/deps.lua', 'akacross/hash.lua', 'akacross/imgui_funcs.lua',
    'akacross/log.lua', 'akacross/notifications.lua', 'akacross/overlay_client.lua',
    'akacross/scale.lua', 'akacross/style.lua', 'akacross/window.lua', 'akacross/omp_browser.lua',
    'akacross/carbJsonConfig.lua', 'akacross/config.lua',
    'akacross/app.lua', 'akacross/font_atlas.lua', 'akacross/fonts.lua', 'akacross/interface.lua',
    'akacross/ui.lua',
    'akacross/hotkeys.lua', 'akacross/keybinds.lua',
    'akacross/update_ui.lua', 'akacross/updater.lua',
    'akacross/commands.lua',
    'akacross/perf.lua', 'akacross/perf_host.lua',   -- /perf, every mod at once
    'autofps/pacing.lua',
}

-- ---------------------------------------------------------------------------
-- Bootstrap (BOOT-2/3): the same bytes in every mod - only the identity locals
-- (MOD_ID, REPO_URL, RELEASE_REF), DEPENDENCIES and OWN_FILES above it differ.
-- lib/akacross/test/entry_check.lua fails any entry whose copy has drifted.
-- ---------------------------------------------------------------------------

-- Pinned to THIS release's tag, never a branch. A repair restores the bytes the
-- installed version shipped; fetching a missing file from main would install
-- newer code nobody asked for, which is an update - and updates are offered,
-- never pushed.
local LIB_URL = REPO_URL .. '/-/raw/' .. RELEASE_REF .. '/lib/'

-- Stage zero: fetch deps.lua itself when it is the file that is missing or too
-- old to run deps.prepare. Natives only - it repairs the thing it would import.
local function bootstrapDeps()
    if type(lua_thread) ~= 'table' or type(downloadUrlToFile) ~= 'function' then
        return false
    end
    local path = getWorkingDirectory() .. '\\lib\\akacross\\deps.lua'
    local probe = io.open(path, 'rb')
    local text = probe and probe:read('*a') or ''
    if probe then probe:close() end
    if text:find('function deps.prepare', 1, true) then return false end
    if #text > 0 then
        -- an old copy is replaced at most once per version: a tag still
        -- serving it must not be refetched every launch
        local markerDir = getWorkingDirectory() .. '\\config\\' .. MOD_ID
        local mf = io.open(markerDir .. '\\.depsboot', 'rb')
        local seen = mf and mf:read('*a')
        if mf then mf:close() end
        if seen == scriptVersion then return false end
        createDirectory(markerDir)
        mf = io.open(markerDir .. '\\.depsboot', 'wb')
        if mf then mf:write(scriptVersion); mf:close() end
    end

    print('[' .. shortName:upper() .. '] lib/akacross/deps.lua is ' .. (#text > 0 and 'too old' or 'missing') .. ' - fetching it, then repairing the rest')
    createDirectory(getWorkingDirectory() .. '\\lib')
    createDirectory(getWorkingDirectory() .. '\\lib\\akacross')
    local staging = path .. '.new'
    os.remove(staging)
    downloadUrlToFile(LIB_URL .. 'akacross/deps.lua', staging, function(_, status)
        if status == 6 then
            lua_thread.create(function()
                wait(750)   -- status 6 fires before the handle closes
                if not loadfile(staging) then os.remove(staging) return end
                os.remove(path)
                if not os.rename(staging, path) then
                    -- Wine/Windows: rename fails while any handle is open
                    local src = io.open(staging, 'rb')
                    local dst = src and io.open(path, 'wb')
                    if dst then dst:write(src:read('*a')); dst:close() end
                    if src then src:close() end
                    os.remove(staging)
                end
                thisScriptRef:reload()
            end)
        end
    end)
    return true
end

if bootstrapDeps() then
    function main() wait(-1) end
    return
end

-- Everything after stage zero is deps.prepare: sync against this release's
-- manifest (fetched once when absent), self-heal missing files, then load
-- DEPENDENCIES in order. `repairing` means a download is under way and the
-- script reloads when it lands, so this instance parks.
local okDeps, deps = pcall(require, 'akacross.deps')
if not (okDeps and type(deps) == 'table' and deps.prepare) then
    print('[' .. shortName:upper() .. '] cannot start - lib/akacross/deps.lua is unavailable')
    return
end
local modules, depReport, repairing = deps.prepare{
    label        = shortName:upper(),
    mod          = MOD_ID,
    version      = scriptVersion,
    manifestUrls = {   -- this version's manifest only; deps rejects any other version
        LIB_URL .. MOD_ID .. '/manifest.lua',
    },
    files        = OWN_FILES,
    baseUrl      = LIB_URL,
    markerDir    = getWorkingDirectory() .. '\\config\\' .. MOD_ID,
    reinstallUrl = REPO_URL .. '/-/releases',
    reload       = function() thisScriptRef:reload() end,
    dependencies = DEPENDENCIES,
}
if repairing then
    function main() wait(-1) end
    return
end
-- deps.load has already printed what is missing and installed a main() that
-- repeats it in chat; a module cannot abort the chunk that required it.
if not depReport.ok then return end

local ffi      = modules.ffi
local memory   = modules.memory
local bit      = modules.bit
local imgui    = modules.imgui
local cursorM  = modules.cursorM
local notification = modules.notification
local styleM   = modules.styleM
local windowM  = modules.windowM
local scaleM   = modules.scaleM
local configM  = modules.configM
local imguiF   = modules.imguiF
local uiM      = modules.uiM
local fontAtlasM = modules.fontAtlasM
local interfaceM = modules.interfaceM
local appM     = modules.appM
local updaterM   = modules.updaterM
local updateUiM  = modules.updateUiM
local hotkeysM = modules.hotkeysM

-- The script's logger (akacross.log): errors and warnings to moonloader.log,
-- info and above to logs\akacross.log as well, shared with the other mods.
local logM = modules.logM
local cmdM = modules.cmdM
local pacingM = modules.pacingM
local log = logM.setup{name = scriptName}

-- ---------------------------------------------------------------------------
-- Paths, colours, constants
-- ---------------------------------------------------------------------------
local workingDir = getWorkingDirectory()

local Paths = {
    config   = workingDir .. '\\config\\',
    resource = workingDir .. '\\resource\\',
}

local Files = {
    -- <= 0.5.2 wrote config/autofps.json by hand; read once to import it
    legacy    = ("%s%s.json"):format(Paths.config, scriptName),
}

-- Only the colours this script actually prints with. The old 60-entry palette
-- plus its two derived tables (clrRGBA / imguiRGBA) were dead weight - nothing
-- read either of them, and clrRGBA was built by calling joinARGB(a,r,g,b) with
-- the arguments in (r,g,b,a) order, so its contents were wrong anyway.
local clr = {
    WHITE     = 0xFFFFFF,
    GREY      = 0xAFAFAF,
    LIGHTBLUE = 0x33CCFF,
    RED       = 0xAA3333,
    YELLOW    = 0xE8E86B,
}

local MIN_FPS       = 5    -- lowest cap the UI will offer
local MAX_FPS       = 800  -- highest value maxFPS may be set to
local MIN_LIMIT_FPS = 4    -- hard floor before the limiter refuses to engage
local MAX_SLEEP_MS  = 250  -- a single present may never stall longer than this
local SPIN_MARGIN_MS = 2   -- tail of the wait that is spun rather than slept
local TICK_MS       = 100  -- mode re-evaluation interval

local resX, resY = getScreenResolution()
resX = tonumber(resX) or 1280
resY = tonumber(resY) or 720

local function deepCopy(original)
    if type(original) ~= "table" then return original end
    local copy = {}
    for k, v in pairs(original) do
        copy[k] = type(v) == "table" and deepCopy(v) or v
    end
    return copy
end

-- ---------------------------------------------------------------------------
-- FFI: high resolution timing
-- ---------------------------------------------------------------------------
-- Everything unused is gone from the cdef block. What was there before carried
-- real hazards rather than just noise:
--
--   * `void Sleep(unsigned long)` was declared *cdecl*. Sleep is __stdcall, and
--     on x86 the callee pops the arguments; calling it through a cdecl ctype
--     makes the caller pop them a second time and walks the stack pointer. It
--     happened to be harmless only because nothing ever called it - this file
--     now does, so the declaration had to be correct.
--   * `typedef unsigned int uint16; typedef unsigned int uint8;` - both 32 bit,
--     both wrong, both unreferenced.
--   * D3DPRESENT_PARAMETERS / IDirect3DDevice9 / HRESULT / the three stub enums
--     were never referenced by anything.
--
-- The counter type is named afps_counter_t rather than LARGE_INTEGER so that a
-- cdef collision with another module loaded into this Lua state is impossible.
-- Only QuadPart is ever read, so the layout is a plain int64 by design.
local kernel32, winmm
local counterBuf
local msPerTick   = 0
local timerUsable = false

do
    local cdefOk, cdefErr = pcall(ffi.cdef, [[
        typedef struct { int64_t QuadPart; } afps_counter_t;

        int  __stdcall QueryPerformanceCounter(afps_counter_t *lpPerformanceCount);
        int  __stdcall QueryPerformanceFrequency(afps_counter_t *lpFrequency);
        void __stdcall Sleep(unsigned long dwMilliseconds);

        unsigned int __stdcall timeBeginPeriod(unsigned int uPeriod);
        unsigned int __stdcall timeEndPeriod(unsigned int uPeriod);
    ]])

    if not cdefOk then
        log.error("ffi.cdef failed: %s", tostring(cdefErr))
    else
        local ok
        ok, kernel32 = pcall(ffi.load, "kernel32.dll")
        if not ok then kernel32 = nil end
        ok, winmm = pcall(ffi.load, "winmm.dll")
        if not ok then winmm = nil end
    end

    -- Separate block on purpose. VirtualAlloc is a common declaration and some
    -- other module in this state may already have it; a redefinition error here
    -- must not take the timing cdefs above down with it. Whether the cdef
    -- succeeds or fails as "already declared", the symbol is callable either way,
    -- so the result is deliberately not checked -- buildStrafeStub pcalls the
    -- actual call instead.
    pcall(ffi.cdef, [[
        void* __stdcall VirtualAlloc(void* lpAddress, uint32_t dwSize,
                                     uint32_t flAllocationType, uint32_t flProtect);
    ]])

    if kernel32 then
        local ok, freqBuf = pcall(ffi.new, "afps_counter_t")
        if ok and freqBuf then
            local queried = pcall(kernel32.QueryPerformanceFrequency, freqBuf)
            local frequency = queried and tonumber(freqBuf.QuadPart) or 0
            -- frequency == 0 would turn every timestamp into inf/nan and every
            -- comparison in the wait loop into a hang
            if frequency and frequency > 0 then
                msPerTick   = 1000 / frequency
                counterBuf  = ffi.new("afps_counter_t")
                timerUsable = counterBuf ~= nil
            end
        end
    end
end

-- Hot path: no pcall, no allocation. counterBuf is a single module-scoped cdata
-- (the old get_current_ms() allocated a fresh LARGE_INTEGER on *every* call,
-- including every iteration of the busy-wait, which is where most of this
-- script's garbage came from). LuaJIT passes an aggregate cdata to a pointer
-- parameter by address, so the struct is handed over directly.
local function nowMs()
    kernel32.QueryPerformanceCounter(counterBuf)
    return tonumber(counterBuf.QuadPart) * msPerTick
end

local timerPeriodSet = false

local function beginHighResTimers()
    if timerPeriodSet or not winmm then return end
    if pcall(winmm.timeBeginPeriod, 1) then timerPeriodSet = true end
end

local function endHighResTimers()
    if not timerPeriodSet then return end
    pcall(winmm.timeEndPeriod, 1)
    timerPeriodSet = false
end

-- Wait until `deadline` (absolute, from nowMs()).
--
-- lowCpu splits the wait in two: sleep the bulk of it (timeBeginPeriod(1) gets
-- Sleep down to ~1ms granularity) and spin only the last SPIN_MARGIN_MS. The
-- old perfect_sleep() spun the whole interval, which pins a core at 100% for
-- however long the cap asks for - at a 60 FPS cap that is roughly 90% of every
-- frame spent burning CPU. Pacing accuracy is unchanged because the spin still
-- owns the final approach.
--
-- Both loops are bounded: nowMs() is monotonic and the caller clamps `deadline`
-- to MAX_SLEEP_MS ahead, so neither can run away.
local function waitUntil(deadline, lowCpu)
    if lowCpu then
        -- Raised lazily, and only in the mode that actually calls Sleep. A pure
        -- spin does not need it, and timeBeginPeriod is a process-wide setting -
        -- worth not touching at all when it buys nothing.
        beginHighResTimers()
        while true do
            -- floor, and bail out below a whole millisecond: Sleep takes an
            -- integer, so a fractional remainder would truncate to Sleep(0) and
            -- turn this into a syscall-per-iteration spin
            local coarse = math.floor(deadline - nowMs() - SPIN_MARGIN_MS)
            if coarse < 1 then break end
            kernel32.Sleep(coarse)
        end
    end
    while nowMs() < deadline do end
end

-- ---------------------------------------------------------------------------
-- Frame limiter
-- ---------------------------------------------------------------------------
-- targetFrameMs is the milliseconds-per-frame the limiter is holding, or nil
-- for "uncapped". Keeping it pre-divided means onD3DPresent does no arithmetic
-- on config tables and cannot index a nil settings table mid-frame.
local targetFrameMs = nil
local lastPresentMs = 0
local lowCpuMode    = true

-- The `timerUsable` test is what keeps onD3DPresent's fast path honest: it is
-- the only thing that can set targetFrameMs to a number, so nowMs() can never
-- be reached with a nil kernel32 or a nil counter buffer.
local function applyLimit(fps)
    fps = tonumber(fps)
    if not timerUsable or not fps or fps ~= fps or fps < MIN_LIMIT_FPS then
        targetFrameMs = nil
        return
    end
    targetFrameMs = 1000 / fps
end

function onD3DPresent()
    if terminating then return end
    local frameMs = targetFrameMs
    if not frameMs then return end

    local now  = nowMs()
    local last = lastPresentMs
    if last > 0 then
        local elapsed = now - last
        -- QPC can read slightly backwards across cores on some older systems.
        -- The previous version measured with timeGetTime(), a DWORD that wraps
        -- every 49.7 days: one wrap made `elapsed` hugely negative and asked
        -- for a sleep of the same magnitude, i.e. a hung game. Both the clamp
        -- below and MAX_SLEEP_MS exist so no reading can produce a long stall.
        if elapsed < 0 then elapsed = 0 end
        if elapsed < frameMs then
            local sleepMs = frameMs - elapsed
            if sleepMs > MAX_SLEEP_MS then sleepMs = MAX_SLEEP_MS end
            waitUntil(now + sleepMs, lowCpuMode)
        end
    end
    lastPresentMs = nowMs()
end

-- ---------------------------------------------------------------------------
-- Clearing the way: SA-MP's frame cap and GTA's frame delay
-- ---------------------------------------------------------------------------
-- The limiter above cannot pace anything the game is already pacing. Two other
-- throttles have to go first, and both used to live in fixes.lua -- they are
-- here now because this is the script that owns frame pacing.
--
-- Both are 1:1 ports of what crashes.asi does (crashes/quickload.cpp,
-- disableFPSLock + FPSStrafeHook, and sampPatches.frameSleepOff2). Neither is
-- "NOP the sleeps", which is what the circulated FPS-unlock snippets do and what
-- fixes.lua did until this moved.
--
-- SA-MP'S FRAME LIMITER  (DL-R1 samp.dll+0xA1A30; the offsets below are
-- byte-identical on R1, R3-1 and R5 -- verified against all four DLLs)
--
--   +0x00  51 56 57 8B F9      push ecx/esi/edi; mov edi,ecx
--   +0x05  E8 <rel32>          call GetTickCount        ; esi = now
--   +0x0C  A1 <lastRecalc>     mov eax, ds:lastRecalcTick
--   +0x11  85 C0               test eax, eax
--   +0x13  75 2C               jne +0x41                ; -> "measure" arm
--     -- init arm, stock code runs this once, on the first call --
--   +0x15  B8 00 00 80 3F      mov eax, 1.0f
--   +0x1A  A3 5C CB B7 00      mov ds:0xB7CB5C, eax     ; CTimer::ms_fTimeStep
--   +0x1F  A3 58 CB B7 00      mov ds:0xB7CB58, eax     ; ms_fTimeStepNonClipped
--   +0x24  C7 05 <samp>, 3.0f
--   +0x2E  ... stamp the tick statics, ret              ; returns WITHOUT sleeping
--     -- measure arm --
--   +0x41  frame counter++; every 250 ms:
--            fps = frames*4 - 4
--            fdivr 50.0f                                ; ts = 50 / fps
--            fstp ds:0xB7CB5C                           ; overwrites GTA's timestep
--            fst  ds:0xB7CB58
--          then one of three throttles:
--   +0x120   menu/idle arm     Sleep(21 - elapsed)      ; ~47 fps floor
--   +0x15D   fpslimit arm      Sleep(1000/fpslimit - elapsed - 1)
--   +0x182   default arm       Sleep(10 - elapsed)      ; the 100 fps cap
--
-- WHY NOT JUST NOP THE THREE SLEEPS
-- ---------------------------------
-- Because the measure arm keeps running, and it keeps writing 50/fps over
-- CTimer::ms_fTimeStep every 250 ms -- a value computed from `frames*4 - 4` and
-- then held constant across the whole next window while the real frame times are
-- now unbounded. Uncapped frame rate plus SA-MP's own timestep on top of GTA's is
-- what makes strafing run at the wrong speed. crashes' hook is literally named
-- FPSStrafeHook for this reason. It also matters here specifically: this script
-- decides the frame rate, so letting SA-MP keep deriving a timestep from a
-- measured FPS it no longer controls is exactly backwards.
--
-- WHAT THIS DOES INSTEAD
-- ----------------------
--  1. A 7-byte jmp at +0x0C into a stub that, every frame, reads GTA's in-game
--     Frame Limiter setting (0xBA6794) and dispatches:
--       setting OFF -> +0x15, the init arm, every frame. No frame counting, no
--                      FPS measurement, no timestep write, and it returns before
--                      reaching any of the three sleeps.
--       setting ON  -> +0x11, so the stock measure arm runs, cap and all.
--     Note what the "on" target really is. The 7-byte jmp is `E9 <rel32>` plus
--     two NOPs, so it eats +0x0C..+0x12 -- and +0x11 is `85 C0`, the very
--     `test eax, eax` being jumped back to. It is NOPs by the time anything
--     lands there. What actually drives the `jne` at +0x13 is the flags left by
--     the stub's own compare: the "on" path is only taken when the setting byte
--     is non-zero, so ZF is clear, so the jne is taken and control reaches the
--     measure arm at +0x41. The lost `mov eax, ds:lastRecalcTick` never mattered
--     for the same reason. crashes works exactly this way -- its `popad` does
--     not restore EFLAGS either -- but the dependency is easy to miss, so: the
--     stub's compare is load-bearing, do not "tidy" it into something that
--     leaves flags in another state.
--  2. NOP the ms_fTimeStep store at +0x1A, so even the init arm leaves GTA's own
--     per-frame timestep alone. ms_fTimeStepNonClipped at +0x1F is left writing
--     1.0f -- that is what crashes leaves as well.
--  3. Disable the +0x182 sleep. crashes writes 00 at +0x182 and 90 at +0x184,
--     which does not decode to anything sane; it gets away with it because that
--     arm is only reachable when the Frame Limiter setting is off, and the hook
--     has already returned by then. This port NOPs the whole `push edx; call
--     [Sleep]` pair instead -- same effect, and no garbage left behind if the
--     hook is ever removed. crashes' exact bytes are still recognised, so an
--     install where crashes.asi got there first is reported, not fought over.
--  4. `push 1` -> `push 0` in SA-MP's Sleep stub (FrameSleepStub, samp+0xA2201 on
--     DL). SA-MP splices that stub over the `call 0x561A80` at gta_sa 0x53E930,
--     inside GTA's own frame-limiter spin, so it is a fourth throttle and it sits
--     ~0x7D8 bytes past the function above.
--
-- The in-game Frame Limiter option therefore becomes the switch: on = stock SA-MP
-- behaviour, off = uncapped and this script's limiter is the only thing pacing
-- frames. GTA's own 14 ms frame delay is a separate throttle in gta_sa.exe --
-- see removeGtaFrameDelay below.
--
-- COEXISTENCE: crashes.asi does all of the SA-MP half itself when crashes.cfg has
-- `fpslimit 1`, and it loads long before MoonLoader. If the hook is already in
-- place this reports it and touches nothing -- writing a second jmp over the
-- first would send crashes' stub into orphaned bytes.
local FRAME_LIMITER_PREF = 0xBA6794   -- CMenuManager::m_bFrameLimiter

local FL_HOOK          = 0x0C   -- mov eax, ds:lastRecalcTick + test eax,eax
local FL_HOOK_LEN      = 7
local FL_RESUME_ON     = 0x11   -- "limiter on" target; NOPed by the hook's tail
local FL_INIT_ARM      = 0x15   -- "limiter off" target; mov eax, 1.0f
local FL_TIMESTEP      = 0x1A   -- mov ds:0xB7CB5C, eax
local FL_TIMESTEP_LEN  = 5
local FL_SLEEP_DEFAULT = 0x182  -- push edx; call dword ptr [Sleep]  -- the 100 fps cap
local FL_SLEEP_MENU    = 0x120  -- push ecx; call dword ptr [Sleep]  -- the ~47 fps floor
local FL_SLEEP_FPSLIM  = 0x15D  -- push eax; call dword ptr [Sleep]  -- /fpslimit
local FL_SLEEP_LEN     = 7      -- push r32 (1) + call dword ptr [imm32] (6)

local STRAFE_STUB_LEN        = 19
local MEM_COMMIT_RESERVE     = 0x3000
local PAGE_EXECUTE_READWRITE = 0x40

-- Bytes the shape check expects, keyed by offset from the function entry.
local FL_SHAPE = {
    [0x00]         = {0x51, 0x56, 0x57, 0x8B, 0xF9},   -- prologue
    [FL_HOOK]      = {0xA1},                           -- mov eax, ds:imm32
    [FL_RESUME_ON] = {0x85, 0xC0, 0x75, 0x2C},         -- test eax,eax; jne
    [FL_INIT_ARM]  = {0xB8, 0x00, 0x00, 0x80, 0x3F},   -- mov eax, 1.0f
    [FL_TIMESTEP]  = {0xA3, 0x5C, 0xCB, 0xB7, 0x00},   -- mov ds:0xB7CB5C, eax
}
local FL_SHAPE_ORDER = {0x00, FL_HOOK, FL_RESUME_ON, FL_INIT_ARM, FL_TIMESTEP}

-- samp.dll RVAs, the second source after the scan below. Only the two
-- symbols this script writes to -- fixes.lua keeps its own table for the F1,
-- radar and debug-label sites it still owns, so neither table repeats the other.
-- All eight values verified by scanning the actual DLLs (R1 1d22eaa2,
-- R3-1 08cf4166, R5 5ba5f0be, DL 449e4f98).
local sampFallback = {
    FrameLimiter   = {DLR1 = 0xA1A30, R1 = 0x9D170, R3 = 0xA14E0, R5 = 0xA1C10},
    FrameSleepStub = {DLR1 = 0xA2201, R1 = 0x9D8F1, R3 = 0xA1CB1, R5 = 0xA23E1},
}

local function sampVersionTag()
    local versions = {[0xFDB60] = "DLR1", [0x31DF13] = "R1", [0x3195DD] = "R2",
                      [0xCC4D0] = "R3",   [0xCBCB0]  = "R4", [0xCBC90]  = "R5"}
    local base = getModuleHandle("samp.dll")
    if not base or base == 0 then return "unknown" end
    -- e_lfanew and AddressOfEntryPoint are both DWORDs, so read them as uint32_t
    -- rather than long (32-bit only because this happens to be a 32-bit process).
    local ok, tag = pcall(function()
        local e_lfanew = ffi.cast("uint32_t*", base + 60)[0]
        local entry    = ffi.cast("uint32_t*", base + e_lfanew + 40)[0]
        return versions[tonumber(entry)]
    end)
    return (ok and tag) or "unknown"
end

-- Signatures for the same two symbols, so a build with no table entry still gets
-- patched and this script needs nothing outside itself. lib/signature_scanner is
-- deliberately NOT used: it is a general-purpose module with a cache file and a
-- log of its own, and two patterns over one section does not justify the coupling
-- (or a second script writing the same cache).
--
-- These are NOT the patterns in lib/signature_scanner/patterns.lua, and the
-- difference matters. That module's FrameLimiter signature covers +0x0C..+0x14
-- and +0x1A..+0x1E -- exactly the bytes the hook and the timestep NOP overwrite.
-- crashes.asi patches before MoonLoader is even loaded, so by the time anything
-- here scans, those bytes are already gone and the signature misses; that is why
-- fixes.lua's log said `via signature (known)` rather than a real match. The
-- patterns below wildcard every byte any of the four patches touches, so they
-- match a stock samp.dll and an already-patched one identically:
--
--   FrameLimiter    +0x00  51 56 57 8B F9        prologue        (never written)
--                   +0x05  E8 ?? ?? ?? ??        call GetTickCount
--                   +0x0A  8B F0                 mov esi, eax    (never written)
--                   +0x0C  ?? x9                 hook lands here
--                   +0x15  B8 00 00 80 3F        mov eax, 1.0f   (never written)
--                   +0x1A  ?? x5                 timestep store, NOPed
--                   +0x1F  A3 58 CB B7 00        ms_fTimeStepNonClipped store
--   FrameSleepStub  6A ??                        push 1 -> push 0, so wildcarded
--                   FF 15 ?? ?? ?? ??            call ds:[Sleep] (relocated slot)
--                   BA 80 1A 56 00 FF E2         mov edx, 0x561A80; jmp edx
--
-- Both verified as exactly 1 match in .text on all four builds, landing on the
-- same RVAs as the table above: R1 0x9D170/0x9D8F0, R3-1 0xA14E0/0xA1CB0,
-- R5 0xA1C10/0xA23E0, DL 0xA1A30/0xA2200.
local sampSignatures = {
    FrameLimiter = {
        pattern = '51 56 57 8B F9 E8 ?? ?? ?? ?? 8B F0 ?? ?? ?? ?? ?? ?? ?? ?? ?? ' ..
                  'B8 00 00 80 3F ?? ?? ?? ?? ?? A3 58 CB B7 00',
        offset  = 0,
    },
    FrameSleepStub = {
        pattern = '6A ?? FF 15 ?? ?? ?? ?? BA 80 1A 56 00 FF E2',
        offset  = 1,   -- the imm8 of the push, which is what gets written
    },
}

-- Where to scan, from the module's in-memory PE headers: read here, chosen by
-- autofps.pacing.ranges (`.text` only whenever there is one - the packed R1/R2
-- builds carry executable packer sections that can give a bogus second match).
local function scanRanges(base)
    local ok, sections = pcall(function()
        local list = {}
        local e_lfanew = tonumber(ffi.cast('uint32_t*', base + 0x3C)[0])
        local nt = base + e_lfanew
        if tonumber(ffi.cast('uint32_t*', nt)[0]) ~= 0x00004550 then   -- 'PE\0\0'
            error('no PE signature at samp.dll+0x' .. ('%X'):format(e_lfanew), 0)
        end
        local count   = tonumber(ffi.cast('uint16_t*', nt + 6)[0])
        local optSize = tonumber(ffi.cast('uint16_t*', nt + 20)[0])
        local table_  = nt + 24 + optSize
        for i = 0, count - 1 do
            local hdr = table_ + i * 40
            list[#list + 1] = {
                name  = (ffi.string(ffi.cast('char*', hdr), 8):gsub('%z+$', '')),
                vsize = tonumber(ffi.cast('uint32_t*', hdr + 8)[0]),
                rva   = tonumber(ffi.cast('uint32_t*', hdr + 12)[0]),
                rsize = tonumber(ffi.cast('uint32_t*', hdr + 16)[0]),
                chars = tonumber(ffi.cast('uint32_t*', hdr + 36)[0]),
            }
        end
        return list
    end)
    return ok and pacingM.ranges(base, sections) or {}
end

-- Returns the single match, or nil plus why. Two matches is treated as a failure
-- rather than "take the first": an ambiguous signature means the assumption these
-- patterns rest on no longer holds, and the offset table is the safer answer.
local function scanSamp(patternText)
    local base = getModuleHandle('samp.dll')
    if not base or base == 0 then return nil, 'samp.dll is not loaded' end

    local bytes, fixed = pacingM.parsePattern(patternText)
    if not bytes or #bytes == 0 then return nil, 'malformed pattern' end

    -- one pointer per section, indexed by offset (an absolute index on a
    -- null-based pointer would wrap above 2 GB on 32-bit LuaJIT). A fault in
    -- the middle of a section is caught here rather than taking the script down.
    local function view(section)
        local p = ffi.cast('uint8_t*', section.va)
        return function(i) return p[i] end
    end
    local ok, found, why = pcall(pacingM.find, view, scanRanges(base), bytes, fixed)
    if not ok then return nil, 'scan faulted: ' .. tostring(found) end
    return found, why
end

-- Resolve one samp.dll symbol: signature scan first, offset table second.
-- Returns va, how  --  or nil, nil, reason
local function resolveSamp(name)
    local base = getModuleHandle('samp.dll')
    if not base or base == 0 then return nil, nil, 'samp.dll is not loaded' end

    local tag  = sampVersionTag()
    local rva  = sampFallback[name] and sampFallback[name][tag]
    local sig  = sampSignatures[name]
    local why  = 'no signature for ' .. name

    if sig then
        local hit, scanWhy = scanSamp(sig.pattern)
        why = scanWhy
        if hit then
            local at = hit + sig.offset
            -- Disagreement between a scan and a hand-measured offset is worth a
            -- line in the log either way: one of the two is wrong, and knowing
            -- which build it happened on is the whole diagnostic.
            if rva and (at - base) ~= rva then
                log.warn("note: %s scanned to rva 0x%X but the table says 0x%X on SAMP %s -- using the scan", name, at - base, rva, tag)
            end
            return at, 'signature'
        end
    end

    if not rva then
        return nil, nil, ('%s: %s, and no offset table entry for SAMP %s'):format(name, why, tag)
    end
    return base + rva, ('table (%s, %s)'):format(tag, why)
end

local function readU8(va)
    return ffi.cast("uint8_t*", va)[0]
end

local function readBytes(va, count)
    local out = {}
    for i = 0, count - 1 do
        local ok, byte = pcall(readU8, va + i)
        if not ok then return nil end
        out[i + 1] = byte
    end
    return out
end

local function hexBytes(va, count)
    local dump = {}
    for i = 0, count - 1 do
        local ok, byte = pcall(readU8, va + i)
        dump[i + 1] = ok and ("%02X"):format(byte) or "??"
    end
    return table.concat(dump, " ")
end

local function hexList(bytes)
    local out = {}
    for i, byte in ipairs(bytes) do out[i] = ("%02X"):format(byte) end
    return table.concat(out, " ")
end

local function bytesAre(va, expected)
    local got = readBytes(va, #expected)
    if not got then return false end
    for i = 1, #expected do
        if got[i] ~= expected[i] then return false end
    end
    return true
end

local function allNop(va, count)
    local got = readBytes(va, count)
    if not got then return false end
    for i = 1, count do
        if got[i] ~= 0x90 then return false end
    end
    return true
end

local function writeU32(p, at, value)
    value = value % 0x100000000
    p[at]     = bit.band(value, 0xFF)
    p[at + 1] = bit.band(bit.rshift(value, 8), 0xFF)
    p[at + 2] = bit.band(bit.rshift(value, 16), 0xFF)
    p[at + 3] = bit.band(bit.rshift(value, 24), 0xFF)
end

-- The dispatch stub, assembled by hand into a fresh RWX page. crashes brackets
-- its compare in pushad/popad; `cmp` writes no registers, so that is redundant
-- and this does without it. The flags it leaves behind are not redundant -- see
-- the note above the constants: the "on" path needs ZF clear when it reaches the
-- `jne` at +0x13, and this compare is what supplies it. popad does not restore
-- EFLAGS, so crashes leaves the same flags at the same place.
--
--   00  80 3D <0xBA6794> 00    cmp byte ptr ds:[frame limiter setting], 0
--   07  75 05                  jne +5
--   09  E9 <rel32>             jmp <function+0x15>   ; setting off, uncapped
--   0E  E9 <rel32>             jmp <function+0x11>   ; setting on, stock
--
-- The page is never freed. A MoonLoader reload re-runs this chunk but the hook
-- installed by the previous run is still live and still pointing into it, so
-- releasing it would leave a jmp into unmapped memory.
local function buildStrafeStub(offVa, onVa)
    -- kernel32 is the handle this script already loaded for the timing calls;
    -- ffi.C also resolves kernel32 exports on Windows, so it is the fallback for
    -- the case where ffi.load failed and kernel32 is nil.
    local lib = kernel32 or ffi.C
    local ok, page = pcall(lib.VirtualAlloc, nil, 4096,
                           MEM_COMMIT_RESERVE, PAGE_EXECUTE_READWRITE)
    if not ok then return nil, "VirtualAlloc is not callable: " .. tostring(page) end
    if page == nil then return nil, "VirtualAlloc refused an RWX page for the dispatch stub" end

    local base = tonumber(ffi.cast("uintptr_t", page))
    local p    = ffi.cast("uint8_t*", page)

    p[0], p[1] = 0x80, 0x3D
    writeU32(p, 2, FRAME_LIMITER_PREF)
    p[6] = 0x00
    p[7], p[8] = 0x75, 0x05
    p[9]  = 0xE9
    writeU32(p, 10, offVa - (base + 14))
    p[14] = 0xE9
    writeU32(p, 15, onVa - (base + STRAFE_STUB_LEN))

    return base
end

-- E9 <rel32> followed by NOPs, the same shape crashes' HookInstall writes.
local function installJmp(at, target, length)
    local bytes = {0xE9}
    local rel = (target - (at + 5)) % 0x100000000
    for shift = 0, 24, 8 do
        bytes[#bytes + 1] = bit.band(bit.rshift(rel, shift), 0xFF)
    end
    for i = 6, length do bytes[i] = 0x90 end

    for i = 1, length do
        memory.setuint8(at + i - 1, bytes[i], true)
    end

    if readU8(at) ~= 0xE9 then return false end
    local landed = tonumber(ffi.cast("uint32_t*", at + 1)[0] + at + 5) % 0x100000000
    return landed == (target % 0x100000000)
end

-- The +0x182 sleep. Three states worth telling apart: stock (NOP it), crashes'
-- own 00/90 write (leave it, crashes owns this function), already NOPed.
local CRASHES_SLEEP_MARK = {0x00, 0xFF, 0x90}

local function disableDefaultSleep(va)
    local at = va + FL_SLEEP_DEFAULT
    if allNop(at, FL_SLEEP_LEN) then return true, "already NOPed" end
    if bytesAre(at, CRASHES_SLEEP_MARK) then return true, "already disabled by crashes.asi" end
    if not bytesAre(at, {0x52, 0xFF, 0x15}) then
        return false, "not a stock `push edx; call [Sleep]` (" .. hexBytes(at, FL_SLEEP_LEN) .. ")"
    end
    memory.fill(at, 0x90, FL_SLEEP_LEN, true)
    if not allNop(at, FL_SLEEP_LEN) then return false, "WRITE DID NOT STICK" end
    return true, "7 bytes NOPed"
end

-- push 1 -> push 0 in the Sleep stub SA-MP splices into GTA's own limiter spin.
local function disableFrameSleepStub()
    local at, how, why = resolveSamp("FrameSleepStub")
    if not at then return false, tostring(why) end

    local ok, imm = pcall(readU8, at)
    if not ok then return false, ("cannot read 0x%X"):format(at) end
    if imm == 0x00 then return true, ("already Sleep(0) at 0x%X via %s"):format(at, how) end
    if imm ~= 0x01 then
        return false, ("expected `push 1` imm8 at 0x%X via %s, found %02X"):format(at, how, imm)
    end
    if readU8(at - 1) ~= 0x6A then
        return false, ("0x%X is not the operand of a `push imm8`"):format(at)
    end

    memory.setuint8(at, 0x00, true)
    if readU8(at) ~= 0x00 then return false, "WRITE DID NOT STICK" end
    return true, ("Sleep(1) -> Sleep(0) at 0x%X (rva 0x%X) via %s")
        :format(at, at - getModuleHandle("samp.dll"), how)
end

-- the patch reports: success, refusals and failures alike, so the level is
-- read from the words (akacross.log guess)
local logPatches = log.scope('patches')
local function afpsPrint(fmt, ...)
    logPatches.line(fmt:format(...))
end

local function removeSampFpsLimit()
    local va, how, why = resolveSamp("FrameLimiter")
    if not va then
        afpsPrint("SAMP frame cap removal is not supported: %s", tostring(why))
        return false
    end

    local ok, first = pcall(readU8, va)
    if not ok then
        afpsPrint("cannot read the frame limiter at 0x%X; not patching", va)
        return false
    end

    -- An old fixes.lua stubbed the entry with `ret`. If that already happened in
    -- this session, put the original `push ecx` back before anything else looks
    -- at the shape.
    if first == 0xC3 then
        memory.setuint8(va, 0x51, true)
        if readU8(va) ~= 0x51 then
            afpsPrint("frame limiter at 0x%X is stubbed and could not be restored", va)
            return false
        end
        afpsPrint("un-stubbed the frame limiter entry at 0x%X (old ret patch)", va)
    end

    -- Somebody already hooked +0x0C -- crashes.asi with `fpslimit 1`, or a
    -- previous run of this script. Either way the dispatch is in place and a
    -- second jmp over the first would strand the existing stub.
    local hookAt = va + FL_HOOK
    local hooked, hookByte = pcall(readU8, hookAt)
    if hooked and hookByte == 0xE9 then
        -- uint32_t + number promotes to a Lua number in LuaJIT, so the sum can
        -- exceed 32 bits; fold it back before printing an address.
        local target = tonumber(ffi.cast("uint32_t*", hookAt + 1)[0] + hookAt + 5) % 0x100000000
        afpsPrint("SAMP frame cap: +0x%X is already hooked to 0x%X -- leaving it to whoever owns it",
            FL_HOOK, target)
        local sleepOk, sleepWhy = disableDefaultSleep(va)
        if not sleepOk then
            afpsPrint("frame limiter +0x%X: %s", FL_SLEEP_DEFAULT, sleepWhy)
        end
        local _, stubWhy = disableFrameSleepStub()
        afpsPrint("SAMP frame sleep stub: %s", stubWhy)
        return true
    end

    -- Do not write into the middle of a function on a build whose shape this has
    -- never been checked against. All five sites are identical on R1/R3-1/R5/DL.
    for _, offset in ipairs(FL_SHAPE_ORDER) do
        local expected = FL_SHAPE[offset]
        if not bytesAre(va + offset, expected) then
            afpsPrint("refusing to patch 0x%X via %s: +0x%X is %s, expected %s",
                va, how, offset, hexBytes(va + offset, #expected), hexList(expected))
            return false
        end
    end

    local stub, stubWhy = buildStrafeStub(va + FL_INIT_ARM, va + FL_RESUME_ON)
    if not stub then
        afpsPrint("SAMP frame cap: %s", tostring(stubWhy))
        return false
    end

    if not installJmp(hookAt, stub, FL_HOOK_LEN) then
        afpsPrint("SAMP frame cap: the jmp at 0x%X did not stick; nothing else was written", hookAt)
        return false
    end

    -- Only now is the timestep store safe to remove: the init arm is what runs
    -- every frame from here on.
    memory.fill(va + FL_TIMESTEP, 0x90, FL_TIMESTEP_LEN, true)
    local timestepOk = allNop(va + FL_TIMESTEP, FL_TIMESTEP_LEN)

    -- fixes.lua up to 0.3.0 NOPed all three sleeps outright. Those writes survive
    -- a MoonLoader reload, and they are on the path the Frame Limiter setting
    -- still selects, so say so rather than quietly leaving the "on" side behaving
    -- unlike stock. A game restart clears them.
    if allNop(va + FL_SLEEP_MENU, FL_SLEEP_LEN) or allNop(va + FL_SLEEP_FPSLIM, FL_SLEEP_LEN) then
        afpsPrint("note: +0x%X/+0x%X are still NOPed from an earlier fixes.lua -- with the Frame Limiter option ON this session is not stock SAMP pacing; restart the game to clear it",
            FL_SLEEP_MENU, FL_SLEEP_FPSLIM)
    end

    local sleepOk, sleepWhy = disableDefaultSleep(va)
    local stubSleepOk, stubSleepWhy = disableFrameSleepStub()

    afpsPrint("SAMP frame cap removed on SAMP %s via %s: 0x%X (rva 0x%X) -- dispatch stub at 0x%X, hook +0x%X, timestep store %s, +0x%X %s",
        sampVersionTag(), how, va, va - getModuleHandle("samp.dll"), stub, FL_HOOK,
        timestepOk and "NOPed" or "WRITE DID NOT STICK", FL_SLEEP_DEFAULT, sleepWhy)
    afpsPrint("SAMP frame sleep stub: %s", stubSleepWhy)
    afpsPrint("uncapped while the in-game Frame Limiter option is OFF; turn it on for stock SAMP pacing")

    return timestepOk and sleepOk and stubSleepOk
end

-- GTA's own frame delay. Separate throttle, separate binary: gta_sa.exe 0x53E920
-- is GTA's frame limiter and it is a busy-wait, not a sleep:
--
--   0x53E930  E8 <rel32>   call 0x561A80    ; elapsed ms  <- SA-MP splices its
--                                           ;   Sleep(1) stub over this call,
--                                           ;   which is FrameSleepStub above
--             ...
--   0x53E94A  83 F8 0E     cmp eax, 0xE     ; 14 ms
--   0x53E94D  72 E1        jb  0x53E930     ; spin
--             ...
--   0x53E963  A3 A8 2C B7  mov ds:0xB72CA8, eax
--   0x53E968  E8 <rel32>   call 0x561B10    ; CTimer::Update
--
-- Writing 0 over the imm8 makes it `cmp eax, 0`, so the `jb` is never taken and
-- the loop falls straight through to CTimer::Update. MTA calls this "remove 14ms
-- wait (was done every other frame for some reason)"; crashes carries the same
-- write as sampPatches.frameSleepOff2.
--
-- Earlier versions of this script wrote 1 here instead of 0, which left a ~1 ms
-- floor the limiter above had to work around. It is 0 now, which is the patch
-- everyone else ships.
--
-- Note this is the delay, not the option: GTA's in-game Frame Limiter setting
-- (0xBA6794) is what the SA-MP dispatch stub reads, and it is untouched.
-- SilentPatch reworks this same area, so the shape is checked rather than
-- assumed -- if it does not read `cmp eax, 0xE / jb`, nothing is written.
--
-- crashes pairs this with `*(BYTE*)0xBAB318 = 0`, which is MTA's DisableVSync
-- (it forces the D3D device reset that normally happens when the loading screen
-- ends). That is a display change rather than a timing one, so it is not here.
local GTA_FRAME_DELAY_CMP = 0x53E94A   -- cmp eax, 0xE
local GTA_FRAME_DELAY_IMM = 0x53E94C   -- the 0xE itself
local GTA_FRAME_DELAY_JB  = 0x53E94D   -- jb 0x53E930

local function removeGtaFrameDelay()
    local ok, imm = pcall(readU8, GTA_FRAME_DELAY_IMM)
    if not ok then
        afpsPrint("cannot read the GTA frame delay at 0x%X; not patching", GTA_FRAME_DELAY_IMM)
        return false
    end

    if imm == 0x00 then
        afpsPrint("GTA frame delay at 0x%X is already 0; nothing to do", GTA_FRAME_DELAY_IMM)
        return true
    end

    if not bytesAre(GTA_FRAME_DELAY_CMP, {0x83, 0xF8, 0x0E}) or
       not bytesAre(GTA_FRAME_DELAY_JB,  {0x72, 0xE1}) then
        afpsPrint("refusing to patch the GTA frame delay at 0x%X: expected `cmp eax, 0xE / jb`, found %s",
            GTA_FRAME_DELAY_CMP, hexBytes(GTA_FRAME_DELAY_CMP, 5))
        return false
    end

    memory.setuint8(GTA_FRAME_DELAY_IMM, 0x00, true)

    local verified = readU8(GTA_FRAME_DELAY_IMM) == 0x00
    afpsPrint("GTA frame delay removed: 0x%X `cmp eax, 0xE` -> `cmp eax, 0` -- %s",
        GTA_FRAME_DELAY_CMP, verified and "the 14 ms spin no longer waits" or "WRITE DID NOT STICK")
    return verified
end

-- Both patches. Called once from main().
local function clearFramePacing()
    removeSampFpsLimit()
    removeGtaFrameDelay()
end

-- ---------------------------------------------------------------------------
-- Configuration
-- ---------------------------------------------------------------------------
local defaults = {
    settings = {
        enable = true,
        maxFPS = 500,
        lowCpu = true,
        uiScale = 1.0,   -- the Interface tab's menu scale
    },
    window = {
        pos = {x = resX / 2, y = resY / 2},
    },
    limits = {
        -- 501 is above the default maxFPS of 500, i.e. the slider's "No limit"
        -- position. Getting into a vehicle is a second or two and it is the one
        -- moment where the extra frames actually buy something, so it starts
        -- uncapped; one drag turns that into a number like any other mode.
        entering  = 501,
        ped       = 100,
        pedint    = 120,
        veh       = 70,
        boat      = 60,
        moto      = 60,
        bike      = 60,
        swim      = 25,
        heli      = 100,
        plane     = 100,
        snipergun = 94,
        spraygun  = 30,
    },
}

local autofps = deepCopy(defaults)

--[[
    config/autofps/settings.json, the set every mod builds. The ranges are what
    the sliders can set - a hand-edited file is clamped back inside them, and
    the window is kept on THIS screen (a file written at 2560x1440 would park
    it off-screen at 1280x720) - and the frame rates are whole numbers.
]]
-- the release (akacross.updater), made below with the chat helper
local release
local cfg = configM.open('autofps')
cfg:register('settings', autofps, {schema = {version = 1,
    ranges = (function()
        local r = {['settings.maxFPS'] = {MIN_FPS, MAX_FPS}, ['settings.uiScale'] = {0.5, 2.0}, ['window.pos.x'] = {0, resX}, ['window.pos.y'] = {0, resY}}
        for key in pairs(defaults.limits) do r['limits.' .. key] = {MIN_FPS, MAX_FPS + 1} end
        return r
    end)(),
    conform = function(t)
        t.settings.maxFPS = math.floor(t.settings.maxFPS + 0.5)
        for key, value in pairs(t.limits) do t.limits[key] = math.floor(value + 0.5) end
    end}})
-- The binds: the Menu key only, which the bind set adds (unbound).
local Keybinds = {}
cfg:register('keybinds', Keybinds, {clear = hotkeysM.clearSaved, schema = {version = 1}})
cfg:autosave{quiet = 2000}

local function clampNumber(value, fallback, lo, hi)
    value = tonumber(value)
    if not value or value ~= value then return fallback end -- nil or NaN
    if value < lo then return lo end
    if value > hi then return hi end
    return value
end

-- Rebuild the config *from the defaults' shape*, pulling across only values
-- that are present and of the right type. That prunes unknown keys, fills
-- missing ones, and makes it structurally impossible for a hand-edited or
-- truncated JSON file to leave a nil where the UI or the limiter reads a
-- number. It replaces the old handleConfigFile/ensureDefaults/checkForIssues/
-- isSparseArray chain, one of whose error paths concatenated an undefined
-- global (`section`) and so crashed while reporting a crash.
local function sanitizeConfig(raw)
    local cfg = deepCopy(defaults)
    if type(raw) ~= "table" then return cfg end

    local settings = type(raw.settings) == "table" and raw.settings or {}
    if settings.enable ~= nil then cfg.settings.enable = settings.enable and true or false end
    if settings.lowCpu ~= nil then cfg.settings.lowCpu = settings.lowCpu and true or false end
    cfg.settings.maxFPS = math.floor(clampNumber(settings.maxFPS, defaults.settings.maxFPS, MIN_FPS, MAX_FPS) + 0.5)
    cfg.settings.uiScale = clampNumber(settings.uiScale, defaults.settings.uiScale, 0.5, 2.0)

    local limits = type(raw.limits) == "table" and raw.limits or {}
    for key, fallback in pairs(defaults.limits) do
        cfg.limits[key] = math.floor(clampNumber(limits[key], fallback, MIN_FPS, MAX_FPS + 1) + 0.5)
    end

    local pos = type(raw.window) == "table" and type(raw.window.pos) == "table" and raw.window.pos or {}
    -- clamped to the *current* resolution: a config written at 2560x1440 used
    -- to park the window off-screen at 1280x720 with no way to drag it back
    cfg.window.pos.x = clampNumber(pos.x, defaults.window.pos.x, 0, resX)
    cfg.window.pos.y = clampNumber(pos.y, defaults.window.pos.y, 0, resY)

    return cfg
end

local function readConfigFile(path)
    local file = io.open(path, "r")
    if not file then return nil, "could not open file" end

    local content = file:read("*a")
    file:close()

    if not content or content:match("^%s*$") then return nil, "file is empty" end

    local ok, decoded = pcall(decodeJson, content)
    if not ok then return nil, "invalid JSON: " .. tostring(decoded) end
    if type(decoded) ~= "table" then return nil, "JSON root is not an object" end
    if next(decoded) == nil then return nil, "JSON object is empty" end

    return decoded, nil
end

local settingsLoaded = false

--- Copy `src` into `dst` without replacing the tables the set holds.
local function mergeInto(dst, src)
    for k, v in pairs(src) do
        if type(v) == 'table' and type(dst[k]) == 'table' then mergeInto(dst[k], v) else dst[k] = v end
    end
end

local function loadSettings()
    settingsLoaded = true
    -- config/autofps.json was written by hand (encodeJson), which cjc cannot
    -- read: decode it once, convert it through sanitizeConfig, keep it as
    -- autofps.json.v1.bak.
    local legacy
    if not doesFileExist(cfg:path('settings')) and doesFileExist(Files.legacy) then
        local raw, err = readConfigFile(Files.legacy)
        if raw then legacy = sanitizeConfig(raw)
        else log.warn("config/autofps.json unreadable (%s); starting from defaults", tostring(err)) end
    end
    release:register(cfg)   -- config/autofps/update.json
    cfg:load()
    if legacy then
        mergeInto(autofps, legacy)
        cfg:save()
        os.remove(Files.legacy .. '.v1.bak')
        os.rename(Files.legacy, Files.legacy .. '.v1.bak')
        log.info("moved config/autofps.json to config/autofps/settings.json")
    end
end

-- ---------------------------------------------------------------------------
-- Mode detection
-- ---------------------------------------------------------------------------

local modeNames = {
    entering  = "Entering a Vehicle",
    ped       = "On Foot (exterior)",
    pedint    = "On Foot (interior)",
    snipergun = "Sniper Gun",
    spraygun  = "Spray Gun",
    heli      = "Helicopter",
    plane     = "Plane",
    boat      = "Boat",
    moto      = "Moto Bike",
    bike      = "Bike",
    veh       = "Car",
    swim      = "Swimming",
}

local sliderDefs = {
    {limitKey = "entering",   id = "##entering"},
    {limitKey = "ped",        id = "##Onfoot"},
    {limitKey = "pedint",     id = "##Onfootint"},
    {limitKey = "veh",        id = "##in cars"},
    {limitKey = "boat",       id = "##in boats"},
    {limitKey = "moto",       id = "##in motorcycles"},
    {limitKey = "bike",       id = "##in bicycles"},
    {limitKey = "swim",       id = "##while swimming"},
    {limitKey = "heli",       id = "##in helicopters"},
    {limitKey = "plane",      id = "##in planes"},
    {limitKey = "snipergun",  id = "##sniper"},
    {limitKey = "spraygun",   id = "##spray"},
}

-- The whole point of this guard: every isChar*/getCar* opcode below takes a
-- handle, and feeding one an invalid handle is a game crash, not a Lua error.
-- The previous version snapshotted `ped = playerPed` once at script load - i.e.
-- before the game had necessarily produced a player - and then called opcodes
-- on it unconditionally, every frame, forever.
local function activePed()
    local handle = playerHandle
    local ped    = playerPed
    if handle == nil or ped == nil then return nil end
    if not isPlayerPlaying(handle) then return nil end
    if not doesCharExist(ped) then return nil end
    return ped
end

local function vehicleModelOf(ped)
    local car = storeCarCharIsInNoSave(ped)
    if car == nil or car == 0 then return nil end
    if not doesVehicleExist(car) then return nil end
    return getCarModel(car)
end

-- One pass, ordered so the cheapest disqualifying test runs first. The old
-- modeData table re-ran up to eleven closures per evaluation, each repeating
-- isCharOnFoot/isCharSwimming/getCurrentCharWeapon, and getModeName() ran the
-- entire set a second time every rendered frame purely to build a window title.
local function detectMode(ped)
    -- What the game says the player is doing; the decision (and its order:
    -- getting in first, a known two-wheeler before the car cap) is
    -- autofps.pacing's.
    local st = {entering = isCharGettingInToACar(ped)}
    if not st.entering then
        st.heli, st.plane, st.boat = isCharInAnyHeli(ped), isCharInAnyPlane(ped), isCharInAnyBoat(ped)
        st.onBike = isCharOnAnyBike(ped)
        if st.onBike then st.model = vehicleModelOf(ped) end
        st.inCar, st.swimming, st.onFoot = isCharInAnyCar(ped), isCharSwimming(ped), isCharOnFoot(ped)
        if st.onFoot then st.weapon, st.interior = getCurrentCharWeapon(ped), getActiveInterior() end
    end
    return pacingM.mode(st)
end

local currentModeKey  = nil
local currentModeName = "Unknown"
local currentLimit    = nil   -- resolved cap for currentModeKey, nil = uncapped

-- The single place the "above maxFPS means uncapped" convention is applied, so
-- the hold-last-value paths below cannot disagree with the live one (the old
-- getDesiredFrameRate returned a raw `lastLimit` that had bypassed this test).
local function limitFor(key)
    return pacingM.limitFor(autofps.limits, autofps.settings.maxFPS, key)
end

-- Returns the FPS cap for the current situation (or nil for "no limit") and the
-- mode key it came from. When the situation cannot be read - pause menu, no
-- player, an unrecognised state - the last known mode is held rather than
-- yanking the cap away mid-game.
local function desiredFrameRate()
    -- Nothing should change while the pause menu is up, and the player ped is
    -- not reliably queryable there either.
    if isPauseMenuActive() then
        return limitFor(currentModeKey), currentModeKey
    end

    local ped = activePed()
    if not ped then
        return limitFor(currentModeKey), currentModeKey
    end

    local key = detectMode(ped) or currentModeKey
    return limitFor(key), key
end

-- ---------------------------------------------------------------------------
-- Menu state
-- ---------------------------------------------------------------------------
local new = imgui.new

--[[
    Design size. NoResize, and the registry's sizer scales it by the resolution
    factor and clamps it to the screen - so this is the 1080p size rather than a
    pixel count that has to be right on every display. (It is no longer a drag
    hit box either: akacross.window derives that from the window itself.)

    624 was measured against this mod's OWN padding and item spacing. Moving to
    akacross.style changed both slightly, which pushed the hint line under the
    bottom edge - and with NoScrollbar set, "under the edge" means invisible
    rather than reachable. Re-measured at 648, then +30 for the Limits /
    Interface tab bar; the tab body is a child that scrolls on a short screen.
]]
local WINDOW_W, WINDOW_H = 470, 678

local menu = {
    initialized = new.bool(false),
    settings = {
        window   = new.bool(false),
        dragging = true,
        size     = imgui.ImVec2(WINDOW_W, WINDOW_H),
        pivot    = imgui.ImVec2(0.5, 0.5),
    },
}

-- The bind set (akacross.hotkeys): made before main() loads the config, so it
-- holds the shipped chords; `menu` adds the bindable Menu key (unbound).
local bindSet = hotkeysM.set{binds = Keybinds, menu = menu.settings.window, log = log}

-- Persistent widget buffers. The previous version called imgui.new.bool/int
-- inside the draw callback, allocating thirteen fresh cdata objects every
-- rendered frame purely to hand ImGui a value it already had.
local ui = {
    enable = new.bool(defaults.settings.enable),
    lowCpu = new.bool(defaults.settings.lowCpu),
    maxFPS = new.int(defaults.settings.maxFPS),
    -- the float the app and the Interface tab hold; the config keeps a number
    uiScale = new.float[1](defaults.settings.uiScale),
    limits = {},
}
for _, def in ipairs(sliderDefs) do
    ui.limits[def.limitKey] = new.int(defaults.limits[def.limitKey])
end

-- akacross.app, made with the settings window below; forward-declared because
-- the config sync asks it to re-bake when a load moves the UI scale.
local app

local function syncUiFromConfig()
    ui.enable[0] = autofps.settings.enable
    ui.lowCpu[0] = autofps.settings.lowCpu
    ui.maxFPS[0] = autofps.settings.maxFPS
    if math.abs(ui.uiScale[0] - (autofps.settings.uiScale or 1.0)) > 0.001 then
        ui.uiScale[0] = autofps.settings.uiScale or 1.0
        interfaceM.resync(ui.uiScale)
        if app then app:requestScale() end
    end
    for _, def in ipairs(sliderDefs) do
        ui.limits[def.limitKey][0] = autofps.limits[def.limitKey]
    end
    lowCpuMode = autofps.settings.lowCpu
end

-- ---------------------------------------------------------------------------
-- Theme
-- ---------------------------------------------------------------------------
--[[
    THE THEME IS akacross.style's NOW, AND THIS FILE NO LONGER CARRIES ONE.

    What used to be here: a 0x12161D..0x3ACFDE palette, a 29-entry STYLE_COLORS
    table, ten StyleVar floats, five StyleVar vec2s, and a pushStyle/popStyle
    pair wrapped around Begin/End with a hand-counted pop. About 110 lines, and
    every one of them a second copy of a decision lib/akacross/style.lua had
    already made - this mod was simply the one the others were matched TO, so
    the copy was the ORIGINAL rather than a fork. That is still two things to
    keep in step.

    apply() writes the LIVE ImGui style rather than pushing, so there is no
    stack to unbalance and the pcall around the window body no longer has to be
    threaded between a push and a pop. Per Lua state, so it restyles only what
    this script draws.

    The accent is the argument. Everything else - the greys, the rounding, the
    padding, the frame heights - is shared, which is the entire point: autofps
    stops being a look that the others chase and becomes one of them.

    TWO accents, not one. apply() splits the role: the bright colour marks what
    is LIVE (check marks, slider grabs, the section headings) and the dim one is
    the resting FILL behind the large areas (headers, hovers, borders,
    separators, selection). Handed only the first, apply() feeds it to both, and
    every one of those large areas comes out as solid cyan. This mod is where
    the two-colour palette came from - #1C6E78 is its own resting fill - so
    passing one argument was the last mod in the folder getting its own look
    wrong.
]]
local ACCENT = {0x3A / 255, 0xCF / 255, 0xDE / 255}          -- #3ACFDE
local ACCENT_DIM = {0x1C / 255, 0x6E / 255, 0x78 / 255}      -- the resting fill, #1C6E78

--[[
    The one colour the shared theme has no equivalent for: the fill behind the
    row whose mode is live right now. It is not a widget colour, it is a
    highlight painted straight onto the draw list, so it stays here - derived
    from the accent above rather than written as a second literal.

    Draw-list colours are packed 0xAABBGGRR, not the 0xAARRGGBB used elsewhere.
]]
local COL_ROW = bit.bor(
    bit.lshift(math.floor(0.10 * 255 + 0.5), 24),
    bit.lshift(0xDE, 16), bit.lshift(0xCF, 8), 0x3A)

-- ---------------------------------------------------------------------------
-- Icons and labels
-- ---------------------------------------------------------------------------
-- fAwesome5 is optional and its TTF can be missing even when the module loads,
-- so every glyph goes through icon() and degrades to nothing rather than drawing
-- the font's fallback box. Icon strings are raw UTF-8 already; they must NOT be
-- passed through u8 (which converts FROM CP1251) or the bytes get mangled.
local function icon(name) return uiM.icon(name) end

local MODE_ICONS = {
    entering = "SIGN_IN_ALT",
    ped = "WALKING",  pedint = "DOOR_OPEN",  snipergun = "CROSSHAIRS",
    spraygun = "SPRAY_CAN", veh = "CAR_SIDE", moto = "MOTORCYCLE",
    bike = "BICYCLE", heli = "HELICOPTER",   plane = "PLANE",
    boat = "SHIP",    swim = "SWIMMER",
}

-- Rows in display order. The long slider captions ("FPS in helicopters") are
-- gone: the value now lives inside the slider and the row sits under a heading,
-- so a short noun is all the label has to carry.
-- Two groups, split on whether you are in something or not, rather than the
-- land/air/water split that came before. "Getting in" is what forced it: it
-- applies to every vehicle, so it belonged to all three of those groups or to
-- none of them, and a section of its own for a single row read as noise.
-- Swimming moves the other way for the same reason - it is a ped state like
-- the rest of ON FOOT, not a vehicle.
local SLIDER_GROUPS = {
    {title = "ON FOOT",  iconName = "WALKING",  keys = {"ped", "pedint", "swim", "snipergun", "spraygun"}},
    {title = "VEHICLES", iconName = "CAR_SIDE", keys = {"entering", "veh", "moto", "bike", "heli", "plane", "boat"}},
}

local ROW_LABELS = {
    entering = "Getting in",
    ped  = "Exterior",   pedint = "Interior",   snipergun = "Sniper scope",
    spraygun = "Spray can", veh = "Car",        moto = "Motorcycle",
    bike = "Bicycle",    heli = "Helicopter",   plane = "Plane",
    boat = "Boat",       swim = "Swimming",
}

local defByKey = {}
for _, def in ipairs(sliderDefs) do defByKey[def.limitKey] = def end

-- Built once, on the first drawn frame rather than at load: icon() only knows
-- whether the glyph font made it in after OnInitialize has run.
local labelsBuilt = false
local RESET_LABEL, UNCAPPED_LABEL, HINT_LABEL, ENABLE_LABEL, LOWCPU_LABEL

local function buildLabels()
    if labelsBuilt then return end
    labelsBuilt = true

    local function withIcon(name, text)
        local glyph = icon(name)
        return glyph ~= "" and (glyph .. "  " .. text) or text
    end

    ENABLE_LABEL   = "Enable Auto FPS"
    LOWCPU_LABEL   = "Low CPU"
    RESET_LABEL    = withIcon("UNDO", "Reset")
    UNCAPPED_LABEL = withIcon("INFINITY", "Uncapped above")
    HINT_LABEL     = "Hold CTRL and click a slider to type an exact value."

    for _, group in ipairs(SLIDER_GROUPS) do
        group.heading = withIcon(group.iconName, group.title)
    end
    for key, text in pairs(ROW_LABELS) do
        defByKey[key].rowLabel = withIcon(MODE_ICONS[key], text)
    end
end

-- ---------------------------------------------------------------------------
-- Window dragging
-- ---------------------------------------------------------------------------
--[[
    GONE - akacross.window does this.

    What was here: a 35-line handleWindowDragging plus three upvalues of drag
    state, a hit test against the pivot-corrected box, a clamp to the display,
    and the SetNextWindowPos(Always vs FirstUseEver) dance at the call site that
    had to know which of those two the drag was in. The registry's _placeWindow
    has done all of it since it landed, for every other window in this folder.
]]

-- ---------------------------------------------------------------------------
-- Chat helper
-- ---------------------------------------------------------------------------
local function formattedAddChatMessage(message, color)
    if not isSampAvailable() then
        log.line(message)   -- no chat yet: keep it on record instead
        return
    end
    sampAddChatMessage(("[%s] {%06x}%s"):format(shortName:upper(), color or clr.WHITE, message), clr.LIGHTBLUE)
end

-- The release (akacross.updater): the offer-only update flow every mod shares -
-- the check, the offer, /afps update, the update window, the "updated from X"
-- notice. Its state is config/autofps/update.json; the UI half is akacross.update_ui.
-- The in-game changelog (META-4), newest first: /afps version and the
-- "updated to" notice read it. Player-facing lines only.
local CHANGELOG = {
    ["0.5.5"] = {
        "Hides under open.mp's in-game server browser (F9) again with open.mp launcher 1.7, whose updated client it did not recognise.",
    },
    ["0.5.4"] = {
        "Hidden while open.mp's in-game server browser (F9) is open, so nothing draws over it; it comes back when the browser closes.",
    },
    ["0.5.3"] = {
        "A missing or damaged file is repaired from this version's own copy, never a newer one.",
        "Settings moved to config/autofps/ (your old autofps.json is imported once).",
        "Settings save themselves two seconds after you stop changing them, and when the game closes.",
        "An Interface tab with the UI scale every akacross mod shares.",
        "A Menu key you can bind to open this window (unbound by default).",
        "Updates are offered, never installed on their own: Interface tab > Updates shows what an update would download, and /afps update installs it. Checking at startup is off by default.",
        "Menus and on-screen panels redraw only when something changes or you use them, which leaves more frames for the game; /perf shows what every akacross mod costs per frame.",
        "A key you have just bound no longer fires on the same press that bound it.",
        "Closing the game no longer releases graphics objects into a device that is shutting down (a crash on exit).",
        "At a large UI scale the labels are no longer cut off (\"Swimmin\", \"Sniper sc\"), and the window opens fully on screen instead of past its edge.",
        "/afps version shows this list.",
    },
}

release = updaterM.release{
    changeLog = CHANGELOG,
    label = 'Auto FPS', mod = MOD_ID, repo = REPO_URL, version = scriptVersion,
    scriptPath = thisScriptRef.path, command = '/afps', log = log,
    say = function(t) formattedAddChatMessage(t) end,
    toast = function(text, kind) notification.Notification(scriptName, text, kind or 'info', 8.0) end,
    reload = function() thisScriptRef:reload() end,
}

-- ---------------------------------------------------------------------------
-- Settings window
-- ---------------------------------------------------------------------------
local WINDOW_FLAGS = imgui.WindowFlags.NoCollapse
                   + imgui.WindowFlags.NoResize
                   + imgui.WindowFlags.NoMove
                   + imgui.WindowFlags.NoScrollbar

-- The mode used to live in the window title, which meant rebuilding that string
-- whenever it changed and carrying a ### id so ImGui would not treat each new
-- title as a new window and reset its position. The header card shows the mode
-- now, so the title is a constant and that whole dance is gone.
-- thisScript().version can come back empty depending on how the host parsed the
-- header, and "Auto FPS  v" with nothing after it looks broken.
local WINDOW_TITLE = (scriptVersion and scriptVersion ~= "")
    and ("Auto FPS  v%s###AutoFPSSettings"):format(scriptVersion)
    or  "Auto FPS###AutoFPSSettings"

--[[
    The same title WITHOUT the ### id, for the drawn bar.

    The id exists so ImGui does not treat "Auto FPS v0.4.0" and "Auto FPS
    v0.4.1" as two different windows and forget where the user put this one.
    ImGui's own title bar splits the string there; a bar we draw ourselves is
    handed `e.title() or name` and prints it, so without this the strip would
    read "Auto FPS  v0.4.0###AutoFPSSettings".
]]
local WINDOW_DISPLAY = WINDOW_TITLE:gsub('###.*$', '')

-- Design pixels at UI scale 1.0, scaled where they are used: raw, the label
-- column stayed 142 px while the text doubled at 2.0 ("Swimmin", "Sniper sc",
-- "Uncapped above" running into its box).
local LABEL_COL_W = 142   -- left column of a slider row (at least: it grows to the widest label)
local MAXFPS_W    = 112

-- Reused every frame, so painting the card, the rules and the row highlight
-- allocates nothing. ImGui only reads these during the call.
local pA, pB      = imgui.ImVec2(0, 0), imgui.ImVec2(0, 0)
local ruleSpan    = imgui.ImVec2(0, 1)
local SPACER_SM   = imgui.ImVec2(0, 4)
scaleM.onRebuild(function() SPACER_SM.y = scaleM.f(4) end)

-- The label column: the design width, or the widest row label plus a gap if
-- that is wider (a font, a language or the 6 px floor can all make it so).
-- Measured inside a frame, once per scale (CalcTextSize needs the atlas).
local labelColW, labelColFor = nil, nil
local function labelColumn()
    local v = scaleM.version()
    if labelColFor ~= v then
        local w = imgui.CalcTextSize(UNCAPPED_LABEL).x
        for _, def in pairs(defByKey) do
            if def.rowLabel then w = math.max(w, imgui.CalcTextSize(def.rowLabel).x) end
        end
        labelColW, labelColFor = math.max(scaleM.f(LABEL_COL_W), w + scaleM.f(12)), v
    end
    return labelColW
end

local function rect(dl, x1, y1, x2, y2, col, rounding)
    pA.x, pA.y = x1, y1
    pB.x, pB.y = x2, y2
    dl:AddRectFilled(pA, pB, col, rounding or 0, 15)
end

-- Cached: formatting these per frame would allocate on every one, and they only
-- change when the detected mode or the resolved cap does.
local modeText, modeTextFor = "Unknown", false
local capText,  capTextFor  = "No limit", false

local function headerStrings()
    if modeTextFor ~= currentModeKey then
        modeTextFor = currentModeKey
        local glyph = currentModeKey and icon(MODE_ICONS[currentModeKey] or "") or ""
        modeText = glyph ~= "" and (glyph .. "  " .. currentModeName) or currentModeName
    end
    if capTextFor ~= currentLimit then
        capTextFor = currentLimit
        capText = currentLimit and ("%d FPS"):format(currentLimit) or "No limit"
    end
    return modeText, capText
end

-- The line under the mode name. Order matters: the most disabling reason wins,
-- so the user is told the one thing actually stopping the cap.
local function statusLine()
    if not timerUsable             then return "No high-resolution timer, limiting is off" end
    if not autofps.settings.enable then return "Auto FPS is switched off" end
    if not currentLimit            then return "This mode is uncapped" end
    return autofps.settings.lowCpu and "Sleeping between frames" or "Spinning between frames"
end

--[[
    The header card is akacross.style's, and the three strings are FUNCTIONS
    because that is what it takes - it calls them once per frame and the
    caching above means they cost a table lookup unless the mode or cap moved.

    `status` in particular must return exactly ONE string with no format
    specifiers in it: style.card feeds the result straight to imgui.TextDisabled,
    which is printf.
]]
local CARD = {
    title  = function() return (headerStrings()) end,
    right  = function() local _, cap = headerStrings() return cap end,
    status = statusLine,
}

local ROW_FMT_VALUE = "%d FPS"
local ROW_FMT_NONE  = "No limit"

local function drawSliderRow(key, maxFPS, avail, sliderW)
    local def   = defByKey[key]
    local value = ui.limits[key]
    local live  = (key == currentModeKey)

    if live then
        local org = imgui.GetCursorScreenPos()
        local h   = imgui.GetFrameHeight()
        rect(imgui.GetWindowDrawList(),
             org.x - scaleM.f(6), org.y - scaleM.f(3), org.x + avail + scaleM.f(6), org.y + h + scaleM.f(3),
             COL_ROW, scaleM.f(4))
    end

    imgui.AlignTextToFramePadding()
    if live then
        -- the live row's label in the accent, read off the live style so it
        -- follows apply() instead of a second copy of the colour
        imgui.TextColored(imgui.GetStyle().Colors[imgui.Col.CheckMark], def.rowLabel)
    else
        imgui.Text(def.rowLabel)
    end

    imgui.SameLine(labelColumn())
    imgui.SetNextItemWidth(sliderW)
    if imgui.SliderInt(def.id, value, MIN_FPS, maxFPS + 1,
                       value[0] > maxFPS and ROW_FMT_NONE or ROW_FMT_VALUE) then
        autofps.limits[key] = value[0]
    end
end

local drawFails = 0

local function drawLimits()
    local x0      = imgui.GetCursorPosX()
    local avail   = imgui.GetContentRegionAvail().x
    local sliderW = avail - labelColumn()

    if imgui.Checkbox(ENABLE_LABEL, ui.enable) then
        autofps.settings.enable = ui.enable[0]
        if not autofps.settings.enable then
            applyLimit(nil)
        end
    end

    imgui.SameLine()
    if imgui.Checkbox(LOWCPU_LABEL, ui.lowCpu) then
        autofps.settings.lowCpu = ui.lowCpu[0]
        lowCpuMode = autofps.settings.lowCpu
    end
    if imgui.IsItemHovered() then
        imgui.SetTooltip("Sleeps most of each capped frame instead of busy-waiting it.\nLeave this on unless you see pacing jitter.")
    end

    local resetSize = imgui.CalcTextSize(RESET_LABEL)
    imgui.SameLine()
    -- scaled like every other metric in this panel: a raw 18 would stay 18
    -- physical pixels while the button beside it grew with the UI factor
    imgui.SetCursorPosX(x0 + avail - resetSize.x - scaleM.f(18))
    if imgui.Button(RESET_LABEL) then
        -- Window placement is deliberately preserved: SetNextWindowPos only
        -- re-asserts while dragging, so resetting the stored position here would
        -- leave the config and the window the user is looking at disagreeing
        -- until the next drag. This button is about the FPS caps.
        local keptX, keptY = autofps.window.pos.x, autofps.window.pos.y
        mergeInto(autofps, deepCopy(defaults))
        autofps.window.pos.x, autofps.window.pos.y = keptX, keptY
        syncUiFromConfig()
    end
    if imgui.IsItemHovered() then
        imgui.SetTooltip("Restore every cap and setting to its default.\nThe window keeps its position.")
    end

    imgui.Dummy(SPACER_SM)

    imgui.AlignTextToFramePadding()
    imgui.Text(UNCAPPED_LABEL)
    imgui.SameLine(labelColumn())
    imgui.SetNextItemWidth(scaleM.f(MAXFPS_W))
    if imgui.InputInt("##afps_maxfps", ui.maxFPS) then
        if ui.maxFPS[0] < MIN_FPS then ui.maxFPS[0] = MIN_FPS end
        if ui.maxFPS[0] > MAX_FPS then ui.maxFPS[0] = MAX_FPS end
        autofps.settings.maxFPS = ui.maxFPS[0]
    end
    if imgui.IsItemHovered() then
        imgui.SetTooltip("A cap set above this value means 'do not limit at all'.\nIt is also the top of every slider below.")
    end

    local maxFPS = autofps.settings.maxFPS
    for _, group in ipairs(SLIDER_GROUPS) do
        styleM.section(group.heading)
        for _, key in ipairs(group.keys) do
            drawSliderRow(key, maxFPS, avail, sliderW)
        end
    end

    imgui.Dummy(SPACER_SM)
    imgui.Separator()
    imgui.TextDisabled(HINT_LABEL)
end

-- The Interface tab every mod carries (akacross.interface): the menu scale
-- behind Apply/Revert, committed by the app before the next frame.
local INTERFACE_OPTS = {
    uiScale = ui.uiScale,
    onApply = function()
        autofps.settings.uiScale = ui.uiScale[0]
        app:requestScale()
    end,
    factors = {
        {label = 'Menus', value = function() return scaleM.get() end},
        {label = 'Resolution', value = function() return scaleM.auto() end},
    },
    -- the Menu key's editor row, under the scale
    extras = function() bindSet:render() end,
}

local TABS = {'Limits', 'Interface'}
local activeTab = 1
local tabBody = imgui.ImVec2(0, 0)

local function drawSettings()
    buildLabels()
    styleM.card(CARD)
    updateUiM.banner(release)
    activeTab = styleM.tabs(TABS, activeTab)
    -- no footer row here, so the body takes the rest of the window
    tabBody.y = imgui.GetContentRegionAvail().y
    if imgui.BeginChild('##afpsTabBody', tabBody, false) then
        if activeTab == 1 then
            drawLimits()
        else
            INTERFACE_OPTS.uiScale = ui.uiScale
            interfaceM.render(INTERFACE_OPTS)
            updateUiM.section(release)
        end
    end
    imgui.EndChild()
end

-- One predicate for "this script is drawing right now", shared by the mimgui
-- subscription and by the cursor consumer below, so the two can never disagree
-- about whether a window is on screen.
local function frameActive()
    return not terminating and menu.initialized[0] and isSampLoaded() and isSampAvailable()
end

local function settingsVisible()
    return frameActive() and menu.settings.window[0]
end

-- Open/close is handled as an *edge on the window bool*, in one place, rather
-- than at each of the three sites that can flip it. The chat command, Escape
-- and ImGui's own titlebar X all just move the bool; this is what notices. The
-- X button in particular used to slip past both save paths entirely.
--[[
    THE WINDOW IS ON akacross.window NOW.

    The subscription below used to carry, inline: an Escape flag drained at the
    top of the frame, an open/close edge detector, the drag call, both
    SetNextWindowPos branches, SetNextWindowSize, and a Begin/End pair with the
    body pcall'd between a style push and pop. The registry owns every one of
    those, and owns them the same way for all nine windows in this folder.

    The two things that are genuinely this mod's - "re-read the config when the
    window opens" and "write it back when it closes" - are the onOpen/onClose
    hooks, which the registry fires on the visibility EDGE. That is exactly what
    the hand-rolled `windowWasOpen` comparison was doing, including for the
    titlebar X that used to slip past both save paths.
]]
-- The config stores the position as a plain {x, y} table (it is JSON), and the
-- registry wants an ImVec2 it can move. This is the bridge: the registry drags
-- the vector, and onClose copies it back out to the config that gets saved.
local settingsPos = imgui.ImVec2(defaults.window.pos.x, defaults.window.pos.y)

-- The UI half every mod shares (akacross.app): the boot and re-bake order, the
-- registry with the shared #1A2029 title bar, the frame (toasts, windows,
-- modals) and its cursor/layer wiring. `spawned` is relaxed for the same
-- reason autobind relaxes it: the menu is usable at the login screen, and the
-- `playing` guard already covers loading, cutscenes and no world.
app = appM.new{
    imgui = imgui, scale = scaleM, style = styleM, window = windowM, cursor = cursorM,
    notification = notification, fontAtlas = fontAtlasM, icons = uiM, imguiF = imguiF,
    name = scriptName, label = shortName:upper(), log = log,
    alive = function() return not terminating end,
    active = function() return menu.initialized[0] and isSampLoaded() and isSampAvailable() end,
    accent = ACCENT, accentDim = ACCENT_DIM, uiScale = ui.uiScale,
    cursorLog = log.scope('cursor').line,
    notificationActive = frameActive,
}
local windows = app.windows

windows:add(WINDOW_TITLE, {
    open = menu.settings.window,
    title = function() return WINDOW_DISPLAY end,
    pos = settingsPos,
    pivot = menu.settings.pivot,
    size = menu.settings.size,
    -- NoTitleBar is how a window adopts the registry's bar; without it ImGui's
    -- own strip is still underneath.
    flags = WINDOW_FLAGS + imgui.WindowFlags.NoTitleBar,
    borderSize = new.float(1),
    dragging = new.bool(true),
    titlebarHeight = new.int(30),
    overlay = new.bool(false),
    role = windowM.ROLE_WINDOW,
    allowCursor = new.bool(true),
    sizer = function(size)
        size.x = scaleM.i(WINDOW_W)
        size.y = scaleM.i(WINDOW_H)
        scaleM.clampToScreen(size, 0.92)
    end,
    -- Re-read the config into the widget buffers on the way in...
    onOpen = function()
        settingsPos.x, settingsPos.y = autofps.window.pos.x, autofps.window.pos.y
        syncUiFromConfig()
        -- akacross.cursor's own thread would pick this up on its next tick;
        -- recomputing here means the pointer appears on THIS frame instead.
        cursorM.update()
    end,
    -- ...and hand the (possibly dragged) position back on the way out. The
    -- caps are written by the controls themselves; the autosave persists both.
    onClose = function()
        autofps.window.pos.x, autofps.window.pos.y = settingsPos.x, settingsPos.y
        cursorM.update()
    end,
    draw = function()
        local ok, err = pcall(drawSettings)
        if not ok then
            drawFails = drawFails + 1
            if drawFails <= 3 then
                log.error("settings window error: %s", tostring(err))
            end
        end
    end,
})

updateUiM.attach(release, app)
app:start()

cursorM.register("autofps:settings", {
    -- exactly the predicate that decides whether the window renders, so it can
    -- never hold the cursor while invisible
    condition = settingsVisible,
    cursor    = true,
    input     = true,
    lock      = false,
})

-- ---------------------------------------------------------------------------
-- Window messages
-- ---------------------------------------------------------------------------
--[[
    Escape closes the focused window, and akacross.window arbitrates that
    across every script using it - which is why this is one delegating call
    rather than the flag-and-drain pair it replaces. The registry consumes the
    message itself and closes on the KEYUP edge; reg:render() runs escapeTick.
]]
function onWindowMessage(msg, wparam, lparam)
    -- An armed rebind takes the key first (Escape included: it cancels the
    -- rebind rather than closing the menu).
    if bindSet:message(msg, wparam) then return end
    windowM.escapeKey(msg, wparam, lparam)
end

-- ---------------------------------------------------------------------------
-- Teardown
-- ---------------------------------------------------------------------------
-- MoonLoader fires this for *every* script that unloads, so the identity check
-- is mandatory, against thisScriptRef like every mod.
function onScriptTerminate(terminated, quitGame)
    if terminated ~= thisScriptRef then return end
    -- Close the exit gate first: everything below can yield or fault, and
    -- the renderer must not still be drawing while it does.
    terminating = true
    pcall(cmdM.release, quitGame)   -- our chat commands; none while the game quits

    targetFrameMs = nil
    endHighResTimers()
    -- Only what is pending, and only from a config that was read: unloading
    -- before main() loaded it writes nothing. File I/O, safe on quit too.
    if settingsLoaded then
        pcall(function() cfg:flush() end)
    end
end

-- ---------------------------------------------------------------------------
-- Main
-- ---------------------------------------------------------------------------
local tickFails = 0

local function tick()
    if not autofps.settings.enable then
        currentLimit = nil
        applyLimit(nil)
        return
    end

    local fps, modeKey = desiredFrameRate()

    if modeKey and modeKey ~= currentModeKey then
        currentModeKey  = modeKey
        currentModeName = modeNames[modeKey] or modeKey
    end

    -- The window reads this rather than re-deriving the cap itself, so the
    -- header can never disagree with what the limiter is actually holding.
    currentLimit = fps
    applyLimit(fps)
end

function main()
    if not isSampLoaded() then return end
    -- the SA-MP API is SAMPFUNCS' (and it needs CLEO for its opcodes)
    if not isSampfuncsLoaded() then log.error('SAMPFUNCS (with CLEO) is required - not starting') return end

    loadSettings()
    -- a file in which every bind is empty gets the shipped chords back
    bindSet:repair(cfg, 'keybinds')
    syncUiFromConfig()

    if not timerUsable then
        log.warn("no high-resolution timer available - the FPS limiter is disabled")
    end

    while not isSampAvailable() do wait(100) end
    release:start()   -- the post-update notice, then the startup check when turned on

    -- Deliberately after isSampAvailable(): samp.dll is fully mapped and settled
    -- by then, so the signature scan reads the real code rather than racing the
    -- loader. Nothing is paced before this point anyway - the limiter only
    -- engages once tick() has run.
    local cleared, clearErr = pcall(clearFramePacing)
    if not cleared then
        log.error("frame pacing patches failed: %s", tostring(clearErr))
    end

    -- Just move the bool; the OnFrame edge detector does the sync/save.
    cmdM.register(shortName, function(params)
        params = params or ""
        -- `/afps log [level|area]`: what autofps shows in chat (akacross.log)
        local logArgs = params:match('^%s*[Ll][Oo][Gg]%f[%A]%s*(.-)%s*$')
        if logArgs then log.reply(logArgs, "/" .. shortName .. " log") return end
        if release:command(params) then return end   -- /afps update
        menu.settings.window[0] = not menu.settings.window[0]
    end)

    menu.initialized[0] = true
    log.info("ready - /afps, /afps update, /afps log")

    formattedAddChatMessage(("%s has loaded successfully! {%06x}Type /%s to adjust fps limits.")
        :format(scriptVersion, clr.GREY, shortName))

    if not timerUsable then
        formattedAddChatMessage("High-resolution timer unavailable - FPS limiting is off.", clr.RED)
    end
    -- a config file the schema had to reset was backed up first; say where
    for _, note in ipairs(cfg:notes()) do formattedAddChatMessage(note, clr.YELLOW) end

    -- The mode only has to be re-derived a few times a second (TICK_MS); the
    -- loop itself runs every frame because a bind press lasts one. A pcall here
    -- means a transient opcode failure reports itself instead of killing the
    -- script.
    local nextTick = 0
    while true do
        wait(0)
        bindSet:poll()
        cfg:poll(getGameTimer())
        local now = os.clock()
        if timerUsable and now >= nextTick then
            nextTick = now + TICK_MS / 1000
            local ok, err = pcall(tick)
            if not ok then
                tickFails = tickFails + 1
                if tickFails <= 3 then
                    log.error("mode update failed: %s", tostring(err))
                end
            end
        end
    end
end
