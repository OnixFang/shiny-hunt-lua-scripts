-- Shiny hunt for gift Pokemon in Pokemon Emerald (starters, givemon scripts).
-- BizHawk GBA core.
--
-- Setup (starters):
--   Route 101 bag event -> pick a starter -> stop at "Do you choose this POKéMON?"
--   Yes/No before confirming. Save state, then run this script.
--
-- Setup (other gifts):
--   Stop at the Yes/No immediately before the mon is received.
--
-- Reloads save state each try, steps gRngValue, presses A (Yes), reads party.
--
-- Gen 3 shiny: (HI(OT) XOR LO(OT) XOR HI(personality) XOR LO(personality)) < 8
-- Gender: personality low byte vs species genderRatio in gSpeciesInfo.

local DOMAIN = "System Bus"
local SLOT = 2

-- === User config ===
-- National dex species ID for the gift you are receiving.
-- Emerald starters: 277 Treecko, 278 Torchic, 279 Mudkip.
local TARGET_SPECIES = 351

-- MON_MALE (0x00), MON_FEMALE (0xFE), or nil for any gender (shiny only).
local TARGET_GENDER = 0x00

local MAX_WAIT_FRAMES = 600
local SETTLE_FRAMES = 2
local LOG_INTERVAL = 500 -- progress log + console clear every N tries (0 = silent until shiny)

-- From pokeemerald.map
local GRNGVALUE = 0x03005d80
local GPLAYER_PARTY_COUNT = 0x020244e9
local GPLAYER_PARTY = 0x020244ec
local GSPECIES_INFO = 0x083203cc
local MON_LEN = 100 -- sizeof(struct Pokemon)
local MON_PERSONALITY_OFF = 0
local MON_OT_ID_OFF = 4
local SPECIES_INFO_SIZE = 28
local GENDER_RATIO_OFF = 0x10

local MON_MALE = 0x00
local MON_FEMALE = 0xFE
local MON_GENDERLESS = 0xFF

local SHINY_ODDS = 8
local RNG_MULT = 1103515245
local RNG_ADD = 24691

local function lcg_step(v)
    return (RNG_MULT * v + RNG_ADD) & 0xFFFFFFFF
end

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

local function write_u32(addr, value)
    memory.write_u32_le(addr, value, DOMAIN)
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

local function advance_rng(steps)
    local rng = read_u32(GRNGVALUE)
    for _ = 1, steps do
        rng = lcg_step(rng)
    end
    write_u32(GRNGVALUE, rng)
end

local function log_progress(msg)
    console.clear()
    console.log(msg)
end

if TARGET_GENDER ~= nil and TARGET_SPECIES == 0 then
    console.log("Set TARGET_SPECIES when using TARGET_GENDER.")
    client.pause()
    return
end

local target_gender_label = TARGET_GENDER and gender_label(TARGET_GENDER) or "any"
console.log(string.format(
    "Hunting shiny species=%d gender=%s — save captured to slot %d",
    TARGET_SPECIES,
    target_gender_label,
    SLOT
))

savestate.saveslot(SLOT)
local tries = 0
local rng_steps = 0
local wrong_gender_shinies = 0

while true do
    tries = tries + 1
    rng_steps = rng_steps + 1

    savestate.loadslot(SLOT)
    advance_rng(rng_steps)

    local party_count_before = memory.read_u8(GPLAYER_PARTY_COUNT, DOMAIN)

    joypad.set({ A = true })
    emu.frameadvance()
    joypad.set({ A = false })

    local waited = 0
    while waited < MAX_WAIT_FRAMES do
        emu.frameadvance()
        waited = waited + 1
        if memory.read_u8(GPLAYER_PARTY_COUNT, DOMAIN) > party_count_before then
            for _ = 1, SETTLE_FRAMES do
                emu.frameadvance()
            end
            break
        end
    end

    local party_count_after = memory.read_u8(GPLAYER_PARTY_COUNT, DOMAIN)
    if party_count_after <= party_count_before then
        console.log(string.format(
            "Try %d: party count stayed at %d after %d frames — wrong save timing or full party; skip",
            tries,
            party_count_before,
            MAX_WAIT_FRAMES
        ))
    else
        local slot = party_count_after - 1
        local base = GPLAYER_PARTY + slot * MON_LEN
        local personality = read_u32(base + MON_PERSONALITY_OFF)
        local ot_id = read_u32(base + MON_OT_ID_OFF)
        local shiny_val = get_shiny_value(ot_id, personality)

        if is_shiny(ot_id, personality) then
            local gender = get_gender(TARGET_SPECIES, personality)
            if TARGET_GENDER == nil or gender == TARGET_GENDER then
                console.log(string.format(
                    "Shiny! Tries=%d rng_steps=%d gender=%s OT=%08X PID=%08X shiny=%04X (waited %d f)",
                    tries, rng_steps, gender_label(gender), ot_id, personality, shiny_val, waited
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
                "Try %d: OT=%08X PID=%08X shiny=%04X — hunting %s",
                tries,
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
