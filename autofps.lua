-- SPDX-License-Identifier: GPL-3.0-or-later
script_name("autofps")
script_description("Per-activity FPS limiter: separate caps for on foot, driving, flying, boating, swimming and aiming.")
script_version("0.5.9")
script_authors("akacross")
script_url("https://github.com/akacross/autofps")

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
local REPO_URL      = 'https://updates.akacross.com/akacross/autofps'
local RELEASE_REF   = 'v' .. scriptVersion

-- Exit gate: set in onScriptTerminate so the draw callback stops before the D3D
-- teardown (docs/CRASH_ANALYSIS.md step 0).
local terminating = false

-- ---------------------------------------------------------------------------
-- Dependencies
-- ---------------------------------------------------------------------------
-- 'moonloader' is loaded for its side effect: the VK_* constants in _G.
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

-- ---------------------------------------------------------------------------
-- Bootstrap (BOOT-2/3): the same bytes in every mod - only the identity locals
-- (MOD_ID, REPO_URL, RELEASE_REF) and DEPENDENCIES above it differ. All it can
-- leave to the shared runtime is deps.boot (sync this release's manifest,
-- repair, load); what stays here fetches lib/akacross/deps.lua itself when it
-- is missing or too old to boot. Natives only: it repairs what it would import.
-- lib/akacross/test/entry_check.lua fails any entry whose copy has drifted.
-- ---------------------------------------------------------------------------
local function bootstrapDeps()
    if type(lua_thread) ~= 'table' or type(downloadUrlToFile) ~= 'function' then return false end
    local wd = getWorkingDirectory()
    local path = wd .. '\\lib\\akacross\\deps.lua'
    local f = io.open(path, 'rb')
    local text = f and f:read('*a') or ''
    if f then f:close() end
    if text:find('function deps.boot', 1, true) then return false end

    -- this release's manifest, for THIS version only: it names deps.lua's URL
    -- (the shared runtime's tag the release was built with)
    local function manifestAt(file)
        local h = io.open(file, 'rb')
        local chunk = h and loadstring(h:read('*a') or '')
        if h then h:close() end
        if not chunk then return nil end
        local ok, m = pcall(setfenv(chunk, {}))
        return ok and type(m) == 'table' and m.version == scriptVersion and type(m.files) == 'table' and m or nil
    end
    -- download, prove it, install, reload
    local function fetch(url, target, proven)
        local staging = target .. '.new'
        createDirectory(target:match('^(.*)\\'))
        os.remove(staging)
        downloadUrlToFile(url, staging, function(_, status)
            if status ~= 6 then return end
            lua_thread.create(function()
                wait(750)   -- status 6 fires before the handle closes
                if not proven(staging) then os.remove(staging) return end
                os.remove(target)
                if not os.rename(staging, target) then
                    -- Wine/Windows: rename fails while any handle is open
                    local src = io.open(staging, 'rb')
                    local dst = src and io.open(target, 'wb')
                    if dst then dst:write(src:read('*a')); dst:close() end
                    if src then src:close() end
                    os.remove(staging)
                end
                thisScriptRef:reload()
            end)
        end)
    end

    local say = '[' .. shortName:upper() .. '] lib/akacross/deps.lua is ' .. (#text > 0 and 'too old' or 'missing')
    local manifestPath = wd .. '\\lib\\' .. MOD_ID .. '\\manifest.lua'
    local m = manifestAt(manifestPath)
    if not m then
        print(say .. " - fetching this release's manifest to find it")
        fetch(REPO_URL .. '/-/raw/' .. RELEASE_REF .. '/lib/' .. MOD_ID .. '/manifest.lua', manifestPath, manifestAt)
        return true
    end
    local spec = m.files['akacross/deps.lua']
    local url = type(spec) == 'table' and type(spec.url) == 'string' and spec.url:find('^https://') and spec.url
    if not url then return false end
    if #text > 0 then
        -- an old copy is replaced at most once per version: a tag still
        -- serving it must not be refetched every launch
        local marker = wd .. '\\config\\' .. MOD_ID .. '\\.depsboot'
        local mf = io.open(marker, 'rb')
        local seen = mf and mf:read('*a')
        if mf then mf:close() end
        if seen == scriptVersion then return false end
        createDirectory(wd .. '\\config\\' .. MOD_ID)
        mf = io.open(marker, 'wb')
        if mf then mf:write(scriptVersion); mf:close() end
    end
    print(say .. ' - fetching it, then repairing the rest')
    fetch(url, path, function(file) return loadfile(file) ~= nil end)
    return true
end
-- 64-bit (ReSAMP's MoonLoader): the releases it would fetch are 32-bit, and deps.lua is
-- installed in lib64. bootstrapDeps itself stays the shared copy (entry_check).
if not (jit and jit.arch == 'x64') and bootstrapDeps() then
    function main() wait(-1) end
    return
end

-- deps.boot: sync against this release's manifest (fetched once when absent),
-- repair what is missing, then load DEPENDENCIES in order. `repairing` means a
-- download is under way and the script reloads when it lands, so this
-- instance parks; a failed load has printed what is missing and installed a
-- main() that repeats it in chat - a module cannot end the chunk that called it.
local okDeps, deps = pcall(require, 'akacross.deps')
if not (okDeps and type(deps) == 'table' and deps.boot) then
    print('[' .. shortName:upper() .. '] cannot start - lib/akacross/deps.lua is unavailable')
    return
end
local modules, depReport, repairing = deps.boot{
    mod = MOD_ID, repo = REPO_URL, ref = RELEASE_REF, version = scriptVersion,
    label = shortName:upper(), script = thisScriptRef, dependencies = DEPENDENCIES,
}
if repairing then
    function main() wait(-1) end
    return
end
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

-- The script's logger (akacross.log).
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

-- Only the colours this script prints with.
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
-- Sleep is __stdcall (a cdecl declaration would pop its argument twice). The
-- counter type is afps_counter_t, not LARGE_INTEGER, so no other module's cdef
-- can collide; only QuadPart is read, so it is a plain int64.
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

    -- A separate block: VirtualAlloc may already be declared in this state, and
    -- that error must not take the timing cdefs with it. The symbol is callable
    -- either way; buildStrafeStub pcalls the call.
    pcall(ffi.cdef, [[
        void* __stdcall VirtualAlloc(void* lpAddress, uint32_t dwSize,
                                     uint32_t flAllocationType, uint32_t flProtect);
    ]])

    if kernel32 then
        local ok, freqBuf = pcall(ffi.new, "afps_counter_t")
        if ok and freqBuf then
            local queried = pcall(kernel32.QueryPerformanceFrequency, freqBuf)
            local frequency = queried and tonumber(freqBuf.QuadPart) or 0
            -- frequency == 0 would make every timestamp inf/nan and the wait
            -- loop a hang.
            if frequency and frequency > 0 then
                msPerTick   = 1000 / frequency
                counterBuf  = ffi.new("afps_counter_t")
                timerUsable = counterBuf ~= nil
            end
        end
    end
end

-- Hot path: no pcall, no allocation (one module-scoped counter buffer, passed by
-- address).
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

-- Wait until `deadline` (absolute, from nowMs()). lowCpu sleeps the bulk
-- (timeBeginPeriod(1) gives ~1ms Sleep) and spins only the last SPIN_MARGIN_MS,
-- so a cap does not pin a core; the spin keeps the accuracy. Both loops are
-- bounded: nowMs() is monotonic and the caller clamps `deadline` to
-- MAX_SLEEP_MS ahead.
local function waitUntil(deadline, lowCpu)
    if lowCpu then
        -- Raised lazily, only in the mode that sleeps: timeBeginPeriod is
        -- process-wide.
        beginHighResTimers()
        while true do
            -- Floored, and nothing below a whole millisecond: Sleep takes an
            -- integer, and Sleep(0) per iteration is a syscall spin.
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
-- The milliseconds per frame being held, or nil for uncapped (pre-divided, so
-- onD3DPresent does no config arithmetic).
local targetFrameMs = nil
local lastPresentMs = 0
local lowCpuMode    = true

-- `timerUsable` is the only way targetFrameMs becomes a number, so nowMs() is
-- never reached without kernel32 and the counter buffer.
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
        -- QPC can read slightly backwards across cores on older systems; the
        -- clamp and MAX_SLEEP_MS keep any reading from becoming a long stall.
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
-- The limiter cannot pace what the game already paces. Both throttles are 1:1
-- ports of crashes.asi (crashes/quickload.cpp: disableFPSLock +
-- FPSStrafeHook, and sampPatches.frameSleepOff2), not "NOP the sleeps".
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
-- NOPing the sleeps alone leaves the measure arm writing 50/fps over
-- CTimer::ms_fTimeStep every 250 ms while frame times are unbounded: wrong
-- strafing speed (crashes' FPSStrafeHook). So:
--  1. A 7-byte jmp at +0x0C into a stub that reads GTA's Frame Limiter
--     setting (0xBA6794) every frame: OFF -> +0x15, the init arm (no
--     measuring, no timestep write, returns before any sleep); ON -> +0x11,
--     stock. The jmp eats +0x0C..+0x12, so +0x11 is NOPs: the `jne` at +0x13
--     runs on the flags of the STUB's compare (ZF clear when the setting is
--     on). That compare is load-bearing - keep the flags as they are.
--  2. NOP the ms_fTimeStep store at +0x1A (ms_fTimeStepNonClipped at +0x1F
--     keeps writing 1.0f, as with crashes).
--  3. NOP the +0x182 `push edx; call [Sleep]`. crashes' own 00/90 write there
--     is recognised and left alone.
--  4. `push 1` -> `push 0` in SA-MP's FrameSleepStub (samp+0xA2201 on DL),
--     spliced over GTA's `call 0x561A80` at 0x53E930: a fourth throttle.
--
-- The in-game Frame Limiter option is the switch: on = stock SA-MP, off =
-- uncapped and this limiter alone. GTA's own 14 ms delay is
-- removeGtaFrameDelay's. With crashes.asi (`fpslimit 1`, loaded before
-- MoonLoader) already hooked, this reports it and touches nothing.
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

-- samp.dll RVAs, the fallback after the scan: only the two symbols written here
-- (fixes.lua keeps its own). Verified against the DLLs (R1 1d22eaa2, R3-1
-- 08cf4166, R5 5ba5f0be, DL 449e4f98).
local sampFallback = {
    FrameLimiter   = {DLR1 = 0xA1A30, R1 = 0x9D170, R3 = 0xA14E0, R5 = 0xA1C10},
    FrameSleepStub = {DLR1 = 0xA2201, R1 = 0x9D8F1, R3 = 0xA1CB1, R5 = 0xA23E1},
}

local function sampVersionTag()
    local versions = {[0xFDB60] = "DLR1", [0x31DF13] = "R1", [0x3195DD] = "R2",
                      [0xCC4D0] = "R3",   [0xCBCB0]  = "R4", [0xCBC90]  = "R5"}
    local base = getModuleHandle("samp.dll")
    if not base or base == 0 then return "unknown" end
    -- e_lfanew and AddressOfEntryPoint are DWORDs: read as uint32_t.
    local ok, tag = pcall(function()
        local e_lfanew = ffi.cast("uint32_t*", base + 60)[0]
        local entry    = ffi.cast("uint32_t*", base + e_lfanew + 40)[0]
        return versions[tonumber(entry)]
    end)
    return (ok and tag) or "unknown"
end

--[[
    Signatures for the same two symbols, so an unlisted build is still
    patched. Not lib/signature_scanner (a cache file and log of its own) and
    not its patterns: its FrameLimiter signature covers the bytes the hook
    and the NOP overwrite, which crashes.asi has already changed by the time
    MoonLoader runs. These wildcard every patched byte, so stock and patched
    DLLs match alike:

      FrameLimiter    +0x00  51 56 57 8B F9        prologue        (never written)
                      +0x05  E8 ?? ?? ?? ??        call GetTickCount
                      +0x0A  8B F0                 mov esi, eax    (never written)
                      +0x0C  ?? x9                 hook lands here
                      +0x15  B8 00 00 80 3F        mov eax, 1.0f   (never written)
                      +0x1A  ?? x5                 timestep store, NOPed
                      +0x1F  A3 58 CB B7 00        ms_fTimeStepNonClipped store
      FrameSleepStub  6A ??                        push 1 -> push 0, so wildcarded
                      FF 15 ?? ?? ?? ??            call ds:[Sleep] (relocated slot)
                      BA 80 1A 56 00 FF E2         mov edx, 0x561A80; jmp edx

    Exactly one match in .text on all four builds, at the table's RVAs: R1
    0x9D170/0x9D8F0, R3-1 0xA14E0/0xA1CB0, R5 0xA1C10/0xA23E0, DL
    0xA1A30/0xA2200.
]]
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

-- Where to scan, from the in-memory PE headers (autofps.pacing.ranges: `.text`
-- only when present; the packed R1/R2 builds have executable packer sections).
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

-- The single match, or nil plus why: two matches means the patterns' assumption
-- broke, and the offset table is safer.
local function scanSamp(patternText)
    local base = getModuleHandle('samp.dll')
    if not base or base == 0 then return nil, 'samp.dll is not loaded' end

    local bytes, fixed = pacingM.parsePattern(patternText)
    if not bytes or #bytes == 0 then return nil, 'malformed pattern' end

    -- One pointer per section, indexed by offset (an absolute index on a
    -- null-based pointer wraps above 2 GB on 32-bit LuaJIT); a fault is caught.
    local function view(section)
        local p = ffi.cast('uint8_t*', section.va)
        return function(i) return p[i] end
    end
    local ok, found, why = pcall(pacingM.find, view, scanRanges(base), bytes, fixed)
    if not ok then return nil, 'scan faulted: ' .. tostring(found) end
    return found, why
end

-- Resolve one samp.dll symbol: signature first, offset table second.
-- -> va, how  |  nil, nil, reason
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
            -- A scan and the table disagreeing is logged: one of them is wrong.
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

--[[
    The dispatch stub, hand-assembled into a fresh RWX page (no pushad/popad:
    `cmp` writes no registers, and its flags are what the `jne` at +0x13
    needs - see above):

      00  80 3D <0xBA6794> 00    cmp byte ptr ds:[frame limiter setting], 0
      07  75 05                  jne +5
      09  E9 <rel32>             jmp <function+0x15>   ; setting off, uncapped
      0E  E9 <rel32>             jmp <function+0x11>   ; setting on, stock

    Never freed: after a MoonLoader reload the previous run's hook still
    points into it.
]]
local function buildStrafeStub(offVa, onVa)
    -- kernel32 from the timing calls, else ffi.C (which resolves kernel32 exports
    -- on Windows).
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

-- The +0x182 sleep: stock (NOP it), crashes' own 00/90 write (leave it), or
-- already NOPed.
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

-- The patch reports; their level is read from the words.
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

    -- An old fixes.lua stubbed the entry with `ret`: restore `push ecx` first.
    if first == 0xC3 then
        memory.setuint8(va, 0x51, true)
        if readU8(va) ~= 0x51 then
            afpsPrint("frame limiter at 0x%X is stubbed and could not be restored", va)
            return false
        end
        afpsPrint("un-stubbed the frame limiter entry at 0x%X (old ret patch)", va)
    end

    -- Already hooked at +0x0C (crashes.asi, or an earlier run): a second jmp would
    -- strand the existing stub.
    local hookAt = va + FL_HOOK
    local hooked, hookByte = pcall(readU8, hookAt)
    if hooked and hookByte == 0xE9 then
        -- uint32_t + number is a Lua number and can exceed 32 bits: folded back.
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

    -- Never write into a function whose shape is unchecked; all five sites
    -- match on R1/R3-1/R5/DL.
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

    -- Safe now: the init arm runs every frame from here on.
    memory.fill(va + FL_TIMESTEP, 0x90, FL_TIMESTEP_LEN, true)
    local timestepOk = allNop(va + FL_TIMESTEP, FL_TIMESTEP_LEN)

    -- An old fixes.lua NOPed all three sleeps; those writes survive a reload and
    -- sit on the Frame Limiter ON path, so it is said (a restart clears them).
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

--[[
    GTA's own frame delay (gta_sa.exe 0x53E920), a busy-wait:

      0x53E930  E8 <rel32>   call 0x561A80    ; elapsed ms  <- SA-MP splices its
                                              ;   Sleep(1) stub over this call,
                                              ;   which is FrameSleepStub above
                ...
      0x53E94A  83 F8 0E     cmp eax, 0xE     ; 14 ms
      0x53E94D  72 E1        jb  0x53E930     ; spin
                ...
      0x53E963  A3 A8 2C B7  mov ds:0xB72CA8, eax
      0x53E968  E8 <rel32>   call 0x561B10    ; CTimer::Update

    0 over the imm8 makes it `cmp eax, 0`: the `jb` never fires (MTA's "remove
    14ms wait"; crashes' frameSleepOff2). The Frame Limiter setting
    (0xBA6794) is untouched. SilentPatch reworks this area, so the shape is
    checked first. crashes' DisableVSync (0xBAB318 = 0) is a display change,
    not done here.
]]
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
    -- ReSAMP (64-bit) has none of these throttles: its own limiter is the in-game
    -- Frame Limiter option, and off is uncapped.
    if jit and jit.arch == 'x64' then
        afpsPrint("64-bit: nothing to patch, uncapped while the in-game Frame Limiter option is OFF")
        return
    end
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
        -- 501 is above maxFPS's default 500: "No limit". Getting in starts
        -- uncapped (a second or two where the frames help).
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

-- config/autofps/settings.json: a hand-edited file is clamped into the sliders'
-- ranges, the window kept on THIS screen, the frame rates whole numbers.
-- The release (akacross.updater), made below with the chat helper.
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

-- Rebuild the config from the defaults' shape, taking only present values of the
-- right type: unknown keys pruned, missing ones filled, never a nil where the UI
-- or the limiter reads a number.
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
    -- Clamped to the current resolution (a position saved at 2560x1440 would be
    -- off-screen at 1280x720).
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
    -- The old hand-written config/autofps.json (cjc cannot read it): decoded
    -- once, sanitized, kept as autofps.json.v1.bak.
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

-- Every isChar*/getCar* opcode below takes a handle, and an invalid handle
-- crashes the game: the ped is checked live, every time.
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

-- One pass, the cheapest disqualifying test first.
local function detectMode(ped)
    -- What the game says the player is doing; the decision (getting in first, a
    -- known two-wheeler before the car cap) is autofps.pacing's.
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

-- The one place "above maxFPS means uncapped" is applied.
local function limitFor(key)
    return pacingM.limitFor(autofps.limits, autofps.settings.maxFPS, key)
end

-- The FPS cap for the situation (nil: no limit) and its mode key. When the
-- situation cannot be read (pause menu, no player, an unknown state) the last
-- mode is held.
local function desiredFrameRate()
    -- Nothing changes in the pause menu (and the ped is not queryable there).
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

-- The 1080p design size (NoResize; the registry scales and clamps it), measured
-- with akacross.style's padding plus the tab bar; the tab body scrolls on a short
-- screen (NoScrollbar would otherwise hide the hint line).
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

-- The bind set (akacross.hotkeys), made before main() loads the config; `menu`
-- adds the (unbound) Menu key.
local bindSet = hotkeysM.set{binds = Keybinds, menu = menu.settings.window, log = log}

-- Persistent widget buffers (no cdata per frame).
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

-- akacross.app, made with the settings window below; forward-declared for the
-- config sync's re-bake.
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
-- akacross.style's, given this mod's accent pair: ACCENT for live marks (checks,
-- grabs, headings), ACCENT_DIM (#1C6E78) for large resting fills. apply() writes
-- the live style (no push/pop), per Lua state.
local ACCENT = {0x3A / 255, 0xCF / 255, 0xDE / 255}          -- #3ACFDE
local ACCENT_DIM = {0x1C / 255, 0x6E / 255, 0x78 / 255}      -- the resting fill, #1C6E78

-- The fill behind the live mode's row, painted on the draw list (0xAABBGGRR),
-- derived from the accent.
local COL_ROW = bit.bor(
    bit.lshift(math.floor(0.10 * 255 + 0.5), 24),
    bit.lshift(0xDE, 16), bit.lshift(0xCF, 8), 0x3A)

-- ---------------------------------------------------------------------------
-- Icons and labels
-- ---------------------------------------------------------------------------
-- Every glyph goes through icon(), which degrades to nothing without the font.
-- Icon strings are UTF-8 already: never through u8 (which converts from CP1251).
local function icon(name) return uiM.icon(name) end

local MODE_ICONS = {
    entering = "SIGN_IN_ALT",
    ped = "WALKING",  pedint = "DOOR_OPEN",  snipergun = "CROSSHAIRS",
    spraygun = "SPRAY_CAN", veh = "CAR_SIDE", moto = "MOTORCYCLE",
    bike = "BICYCLE", heli = "HELICOPTER",   plane = "PLANE",
    boat = "SHIP",    swim = "SWIMMER",
}

-- Rows in display order, in two groups: on foot (swimming included) and in
-- something (getting in applies to every vehicle).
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

-- Built on the first drawn frame: icon() knows the glyphs only after
-- OnInitialize.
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
-- Chat helper
-- ---------------------------------------------------------------------------
local function formattedAddChatMessage(message, color)
    if not isSampAvailable() then
        log.line(message)   -- no chat yet: keep it on record instead
        return
    end
    sampAddChatMessage(("[%s] {%06x}%s"):format(shortName:upper(), color or clr.WHITE, message), clr.LIGHTBLUE)
end

-- The release (akacross.updater): config/autofps/update.json; the UI half is
-- akacross.update_ui.

release = updaterM.release{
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

-- A constant title (the header card shows the mode). thisScript().version can be
-- empty, and "Auto FPS  v" looks broken.
local WINDOW_TITLE = (scriptVersion and scriptVersion ~= "")
    and ("Auto FPS  v%s###AutoFPSSettings"):format(scriptVersion)
    or  "Auto FPS###AutoFPSSettings"

-- The title without its ### id (which keeps the window's identity across
-- versions), for the drawn bar.
local WINDOW_DISPLAY = WINDOW_TITLE:gsub('###.*$', '')

-- Design pixels at UI scale 1.0, scaled where used.
local LABEL_COL_W = 142   -- left column of a slider row (at least: it grows to the widest label)
local MAXFPS_W    = 112

-- Reused every frame (ImGui reads them only during the call).
local pA, pB      = imgui.ImVec2(0, 0), imgui.ImVec2(0, 0)
local ruleSpan    = imgui.ImVec2(0, 1)
local SPACER_SM   = imgui.ImVec2(0, 4)
scaleM.onRebuild(function() SPACER_SM.y = scaleM.f(4) end)

-- The label column: the design width, or the widest row label plus a gap. Measured
-- inside a frame, once per scale (CalcTextSize needs the atlas).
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

-- Cached: they change only with the mode or the resolved cap.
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

-- The line under the mode name: the most disabling reason wins.
local function statusLine()
    if not timerUsable             then return "No high-resolution timer, limiting is off" end
    if not autofps.settings.enable then return "Auto FPS is switched off" end
    if not currentLimit            then return "This mode is uncapped" end
    return autofps.settings.lowCpu and "Sleeping between frames" or "Spinning between frames"
end

-- The header card (akacross.style.card) calls these every frame, so they return
-- cached strings. `status` goes to imgui.TextDisabled (printf): one string, no
-- format specifiers.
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
        -- The live row's label in the accent, read off the live style.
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
    -- Scaled like every other metric here.
    imgui.SetCursorPosX(x0 + avail - resetSize.x - scaleM.f(18))
    if imgui.Button(RESET_LABEL) then
        -- The window placement is kept: this button resets the FPS caps.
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

-- The Interface tab (akacross.interface): the menu scale behind Apply/Revert.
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

-- "This script is drawing now", for the mimgui subscription and the cursor
-- consumer alike.
local function frameActive()
    return not terminating and menu.initialized[0] and isSampLoaded() and isSampAvailable()
end

local function settingsVisible()
    return frameActive() and menu.settings.window[0]
end

-- The window is akacross.window's; this mod's part is onOpen (re-read the config)
-- and onClose (write it back), on the visibility edge - whichever of the chat
-- command, Escape or the titlebar X closed it.
-- The config keeps the position as a plain {x, y} (JSON); the registry drags this
-- ImVec2, and onClose copies it back.
local settingsPos = imgui.ImVec2(defaults.window.pos.x, defaults.window.pos.y)

-- The shared UI half (akacross.app). `spawned` is relaxed: the menu works at the
-- login screen, and `playing` covers loading, cutscenes and no world.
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
    -- NoTitleBar: the registry's drawn bar.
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
        -- Recomputed now, so the pointer appears this frame.
        cursorM.update()
    end,
    -- ...and the (possibly dragged) position handed back; the autosave persists
    -- both.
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
    -- The render predicate: never the cursor while invisible.
    condition = settingsVisible,
    cursor    = true,
    input     = true,
    lock      = false,
})

-- ---------------------------------------------------------------------------
-- Window messages
-- ---------------------------------------------------------------------------
-- Escape closes the focused window (akacross.window arbitrates across scripts).
function onWindowMessage(msg, wparam, lparam)
    -- An armed rebind takes the key first (Escape cancels it).
    if bindSet:message(msg, wparam, lparam) then return end
    windowM.escapeKey(msg, wparam, lparam)
end

-- ---------------------------------------------------------------------------
-- Teardown
-- ---------------------------------------------------------------------------
-- MoonLoader fires this for every unloading script: check the identity.
function onScriptTerminate(terminated, quitGame)
    if terminated ~= thisScriptRef then return end
    -- Close the exit gate first.
    terminating = true
    pcall(cmdM.release, quitGame)   -- our chat commands; none while the game quits

    targetFrameMs = nil
    endHighResTimers()
    -- Only what is pending, and only from a config that was read.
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

    -- The window reads this, so the header matches what the limiter holds.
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

    -- After isSampAvailable(): samp.dll is mapped and settled, so the scan reads
    -- real code. Nothing is paced before tick() runs anyway.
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

    -- The mode is re-derived a few times a second (TICK_MS); the loop runs every
    -- frame (a bind press lasts one). pcall'd: a transient opcode failure reports
    -- itself.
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
