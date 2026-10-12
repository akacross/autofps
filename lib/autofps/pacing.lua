-- SPDX-License-Identifier: GPL-3.0-or-later
--[[
    autofps.pacing - the decisions behind the limiter, with no game in them.

    The entry reads memory and asks the game what the player is doing; this
    module decides: how a byte signature is written and where exactly one match
    of it is, which PE sections to scan, which situation (mode) a frame is in,
    and what cap that means. All of it runs under plain luajit (TEST-2:
    lib/autofps/test/autofps_test.lua) - the signature scan against a byte
    string standing in for samp.dll.
]]

local M = { _VERSION = '0.1.0' }

--- '6A ?? FF 15' -> bytes, fixed (a `??` byte matches anything). nil on a bad token.
function M.parsePattern(text)
    local bytes, fixed = {}, {}
    for token in tostring(text or ''):gmatch('%S+') do
        if token:find('?', 1, true) then
            bytes[#bytes + 1] = 0
            fixed[#fixed + 1] = false
        else
            local value = tonumber(token, 16)
            if not value or value > 0xFF then return nil end
            bytes[#bytes + 1] = value
            fixed[#fixed + 1] = true
        end
    end
    return bytes, fixed
end

--[[
    find(view, ranges, bytes, fixed) -> address, or nil + why

    `view(section)` returns a reader for one section, `read(i)` being the byte
    at offset i from section.va - so the caller casts one pointer per section
    and indexes it, which is both fast and safe above 2 GB. `ranges` are
    {va, size}. Exactly one match is an answer: two mean the assumption the
    signature rests on no longer holds, and the caller's offset table is the
    safer one. Every pattern starts with a fixed byte, so it is a real filter.
]]
function M.find(view, ranges, bytes, fixed)
    local n = #bytes
    if n == 0 then return nil, 'malformed pattern' end
    local first, found = bytes[1], nil
    for _, section in ipairs(ranges) do
        local read = view(section)
        for i = 0, section.size - n do
            if read(i) == first then
                local hit = true
                for j = 2, n do
                    if fixed[j] and read(i + j - 1) ~= bytes[j] then hit = false break end
                end
                if hit then
                    if found then return nil, 'more than one match' end
                    found = section.va + i
                end
            end
        end
    end
    if not found then return nil, 'no match' end
    return found
end

local IMAGE_SCN_CNT_CODE    = 0x00000020
local IMAGE_SCN_MEM_EXECUTE = 0x20000000
local IMAGE_SCN_DISCARDABLE = 0x02000000
local function has(flags, bitv) return math.floor(flags / bitv) % 2 == 1 end

--[[
    ranges(base, sections) -> {{va, size}} to scan. `sections` are the PE
    section headers {name, vsize, rsize, rva, chars}.

    `.text` and nothing else whenever there is one: samp R1 and R2 ship packed
    with three extra executable `.poopN` sections, only one of them
    DISCARDABLE, so "every non-discardable code section" walks a megabyte of
    mutated packer data that can produce a second, bogus match. A build with
    no `.text` falls back to the executable sections. VirtualSize is the bound
    in memory (SizeOfRawData when it is 0).
]]
function M.ranges(base, sections)
    local text, code = {}, {}
    for _, s in ipairs(sections) do
        local size = (s.vsize or 0) > 0 and s.vsize or (s.rsize or 0)
        local chars = s.chars or 0
        local exec = has(chars, IMAGE_SCN_CNT_CODE) or has(chars, IMAGE_SCN_MEM_EXECUTE)
        if size > 0 and not has(chars, IMAGE_SCN_DISCARDABLE) then
            if s.name == '.text' then
                text[#text + 1] = {va = base + s.rva, size = size}
            elseif exec then
                code[#code + 1] = {va = base + s.rva, size = size}
            end
        end
    end
    return (#text > 0) and text or code
end

M.MOTO_MODELS = {[461] = true, [462] = true, [463] = true, [468] = true, [521] = true,
                 [522] = true, [523] = true, [581] = true, [586] = true}
M.BIKE_MODELS = {[481] = true, [509] = true, [510] = true}

--[[
    mode(s) -> the limit key for this frame, or nil when nothing applies.

    s: entering, heli, plane, boat, onBike, model, inCar, swimming, onFoot,
    weapon, interior - what the game answered for the player. Getting in is
    checked first: partway through the animation the ped already reads as in
    the car. An unlisted two-wheeler (Pizzaboy, Quad) takes the car cap.
]]
function M.mode(s)
    if s.entering then return 'entering' end
    if s.heli then return 'heli' end
    if s.plane then return 'plane' end
    if s.boat then return 'boat' end
    if s.onBike and s.model then
        if M.MOTO_MODELS[s.model] then return 'moto' end
        if M.BIKE_MODELS[s.model] then return 'bike' end
    end
    if s.inCar then return 'veh' end
    if s.swimming then return 'swim' end
    if s.onFoot then
        if s.weapon == 34 then return 'snipergun' end
        if s.weapon == 41 then return 'spraygun' end
        return (s.interior or 0) ~= 0 and 'pedint' or 'ped'
    end
    return nil
end

--- The cap for a mode key: a number at or under maxFPS, else nil (uncapped).
--- The one place "above maxFPS means no limit" is applied.
function M.limitFor(limits, maxFPS, key)
    if not key then return nil end
    local limit = limits[key]
    if type(limit) ~= 'number' then return nil end
    if limit > maxFPS then return nil end
    return limit
end

return M
