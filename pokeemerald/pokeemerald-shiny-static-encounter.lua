-- Shiny hunt for scripted static encounters in Pokemon Emerald.
-- BizHawk GBA core.
--
-- Setup:
--   Stand on the talk tile, facing the static Pokemon, before pressing A.
--   The script saves slot 2 itself, then walks one frame per try.
--
-- Each try reloads that slot, advances one frame (VBlank calls Random() once),
-- saves the new origin, presses A, and reads gEnemyParty[0] once setwildbattle
-- has generated the mon. Personality is Random32() (two Random() results), so
-- one frame hits every PID reachable from this save.
--
-- Gen 3 shiny: (HI(OT) XOR LO(OT) XOR HI(personality) XOR LO(personality)) < 8
-- Gender: personality low byte vs species genderRatio in gSpeciesInfo.
--
-- TARGET_SPECIES is the internal index, not the National Dex number.
--   Regirock 401, Regice 402, Registeel 403, Kyogre 404, Groudon 405,
--   Rayquaza 406, Latias 407, Latios 408, Deoxys 410,
--   Mew 151, Lugia 249, Ho-Oh 250, Sudowoodo 185, Kecleon 317.

local DOMAIN = "System Bus"
local SLOT = 2

-- === User config ===
local TARGET_SPECIES = 317

-- MON_MALE (0x00), MON_FEMALE (0xFE), or nil for any gender (shiny only).
local TARGET_GENDER = nil

local MAX_WAIT_FRAMES = 600
local LOG_INTERVAL = 10 -- progress log + console clear every N tries (0 = silent until shiny)

-- From pokeemerald.map
local GENEMY_PARTY = 0x02024744
local GSPECIES_INFO = 0x083203cc
local MON_PERSONALITY_OFF = 0
local MON_OT_ID_OFF = 4
local SECURE_OFF = 32 -- encrypted substructs
local SUBSTRUCT_BYTES = 12
local SPECIES_INFO_SIZE = 28
local GENDER_RATIO_OFF = 0x10

-- Physical slot of substruct 0 (species) for personality % 24. GetSubstruct cases 0-23.
local SUBSTRUCT0_SLOT = {
    0, 0, 0, 0, 0, 0,
    1, 1, 2, 3, 2, 3,
    1, 1, 2, 3, 2, 3,
    1, 1, 2, 3, 2, 3,
}

local MON_MALE = 0x00
local MON_FEMALE = 0xFE
local MON_GENDERLESS = 0xFF

local SHINY_ODDS = 8

local function u16(v)
    return v & 0xFFFF
end

local function hi_half(v)
    return v >> 16
end

local function get_shiny_value(ot_id, personality)
    return hi_half(ot_id) ~ u16(ot_id) ~ hi_half(personality) ~ u16(personality)
end

local function is_shiny(ot_id, personality)
    return get_shiny_value(ot_id, personality) < SHINY_ODDS
end

local function read_u32(addr)
    return memory.read_u32_le(addr, DOMAIN)
end

local function get_species_gender_ratio(species)
    return memory.read_u8(GSPECIES_INFO + species * SPECIES_INFO_SIZE + GENDER_RATIO_OFF, DOMAIN)
end

local function get_gender(species, personality)
    local ratio = get_species_gender_ratio(species)
    if ratio == MON_MALE or ratio == MON_FEMALE or ratio == MON_GENDERLESS then
        return ratio
    end
    if ratio > (personality & 0xFF) then
        return MON_FEMALE
    end
    return MON_MALE
end

local function gender_label(gender)
    if gender == MON_MALE then
        return "male"
    elseif gender == MON_FEMALE then
        return "female"
    end
    return "genderless"
end

local function log_progress(msg)
    console.clear()
    console.log(msg)
end

-- Decrypt substruct 0 and return species, personality, otId.
local function read_enemy_mon()
    local personality = read_u32(GENEMY_PARTY + MON_PERSONALITY_OFF)
    local ot_id = read_u32(GENEMY_PARTY + MON_OT_ID_OFF)
    local slot = SUBSTRUCT0_SLOT[(personality % 24) + 1]
    local word = read_u32(GENEMY_PARTY + SECURE_OFF + slot * SUBSTRUCT_BYTES)
    word = word ~ ot_id ~ personality
    return u16(word), personality, ot_id
end

if TARGET_GENDER ~= nil and TARGET_SPECIES == 0 then
    console.log("Set TARGET_SPECIES when using TARGET_GENDER.")
    client.pause()
    return
end

local target_gender_label = TARGET_GENDER and gender_label(TARGET_GENDER) or "any"
console.log(string.format(
    "Hunting shiny static species=%d gender=%s — save captured to slot %d",
    TARGET_SPECIES,
    target_gender_label,
    SLOT
))

savestate.saveslot(SLOT)
local tries = 0
local wrong_gender_shinies = 0

while true do
    tries = tries + 1

    savestate.loadslot(SLOT)
    local pid_before = read_u32(GENEMY_PARTY + MON_PERSONALITY_OFF)

    -- One frame walks gRngValue (VBlank Random). A stays released so this frame
    -- does not start the talk script. Save so the next try starts here.
    joypad.set({})
    emu.frameadvance()
    savestate.saveslot(SLOT)

    joypad.set({})
    for _ = 1, 3 do
        joypad.set({ A = true })
        emu.frameadvance()
    end
    joypad.set({})

    -- setwildbattle writes gEnemyParty before the battle intro.
    -- Require a new personality, the target species, and the same PID/OT for 2 frames.
    local timeout = MAX_WAIT_FRAMES
    local prev_pid, prev_ot = nil, nil
    local species, personality, ot_id = 0, 0, 0
    local mon_ready = false
    while timeout > 0 do
        emu.frameadvance()
        timeout = timeout - 1
        species, personality, ot_id = read_enemy_mon()
        if personality ~= pid_before and species == TARGET_SPECIES then
            if prev_pid == personality and prev_ot == ot_id then
                mon_ready = true
                break
            end
            prev_pid, prev_ot = personality, ot_id
        else
            prev_pid, prev_ot = nil, nil
        end
    end

    if not mon_ready then
        console.log(string.format(
            "Try %d: timeout waiting for species %d — check TARGET_SPECIES, save timing, or increase MAX_WAIT_FRAMES",
            tries,
            TARGET_SPECIES
        ))
    else
        local shiny_val = get_shiny_value(ot_id, personality)
        if is_shiny(ot_id, personality) then
            local gender = get_gender(TARGET_SPECIES, personality)
            if TARGET_GENDER == nil or gender == TARGET_GENDER then
                console.log(string.format(
                    "Shiny! Tries=%d gender=%s OT=%08X PID=%08X shiny=%04X",
                    tries,
                    gender_label(gender),
                    ot_id,
                    personality,
                    shiny_val
                ))
                break
            else
                wrong_gender_shinies = wrong_gender_shinies + 1
                console.log(string.format(
                    "Shiny wrong gender: got %s, want %s (#%d) try=%d PID=%08X shiny=%04X — keep hunting",
                    gender_label(gender),
                    target_gender_label,
                    wrong_gender_shinies,
                    tries,
                    personality,
                    shiny_val
                ))
            end
        elseif LOG_INTERVAL > 0 and tries % LOG_INTERVAL == 0 then
            local progress = string.format(
                "Try %d: species=%d OT=%08X PID=%08X shiny=%04X — hunting %s",
                tries,
                species,
                ot_id,
                personality,
                shiny_val,
                target_gender_label
            )
            if wrong_gender_shinies > 0 then
                progress = progress .. string.format(" | wrong-gender shinies: %d", wrong_gender_shinies)
            end
            log_progress(progress)
        end
    end
end

client.pause()
