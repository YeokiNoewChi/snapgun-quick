-- snapgun_quick.luau  (VISE Luau script, game build 1.0.2.1, single-player)
--
-- Snap gun on one button. The game's own USE SNAP GUN prompt, animation, minigame rings and
-- sounds all stay; this script and its helper plugin only play the minigame for you:
--   * the left ring is steered onto the spot and held there (this script), and
--   * each press of triangle counts as one press of the minigame (plugins/snapgun_press.asi);
--     3 to 6 presses open the lock.
--
-- How the two parts talk: the script sees the button through the game's own controls, whatever
-- kind of controller it is, and writes one line per press to vise.log. The plugin follows the end
-- of vise.log and acts on those lines. DO NOT change the wording of the "press ... seen" line
-- below without changing the plugin to match.
--
-- The script only READS game memory (vise.memory.read) and feeds the game's own snap gun stick
-- control. Everything it reads is checked against game build 1.0.2.1 first.

local CFG = {
    settle_s   = 1.2,      -- presses this soon after the start are not counted (the gun is still coming out)
    press_gap_s = 0.12,    -- least time between two counted presses
    give_up_s  = 120,      -- a start with no unlock after this long is forgotten
    scan_ms    = 250,      -- how often the door ahead is looked at
    pad_button = "Y",      -- extra button for XInput pads (triangle / Y)
    key        = "F",      -- extra key
}

local NO_HANDLE = string.rep("\0", 16)
local NO_DOOR   = "0x0000000000000000"

local function say(msg) vise.log("[snapgun] " .. msg) end

local function call(name, sig, ...)
    local r = table.pack(pcall(vise.native.call, name, sig, ...))
    if not r[1] then
        say(name .. " failed: " .. tostring(r[2]))
        return nil
    end
    return table.unpack(r, 2, r.n)
end

-- The door record of an entity, or nil. _GET_DOOR_FROM_ENTITY faults on an entity that is
-- not a door, so ask _IS_PROP_A_DOOR first.
local function door_of(ent)
    if type(ent) ~= "string" or #ent ~= 16 or ent == NO_HANDLE then return nil end
    if call("OBJECT::_IS_PROP_A_DOOR", "h->b", ent) ~= true then return nil end
    return call("OBJECT::_GET_DOOR_FROM_ENTITY", "h->u64", ent)
end

-- What stands in front of the player: a ray from the chest along the way the character faces.
--   START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE(start, end, flags, ignore entity, options) -> ray
--   GET_SHAPE_TEST_RESULT(ray, *hit, *where, *normal, *entity, false) -> state
local RAY_REACH = 3.5
local function facing(me, px, py, pz)
    local h = call("ENTITY::GET_ENTITY_HEADING", "h->f32", me)   -- radians
    if not h then return nil end
    local fx, fy = -math.sin(h), math.cos(h)
    for _, dz in ipairs({ 0.2, -0.4 }) do
        local ray = call("SHAPETEST::START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE", "v3,v3,i32,h,i32->i32",
            px, py, pz + dz, px + fx * RAY_REACH, py + fy * RAY_REACH, pz + dz, 511, me, 7)
        if ray and ray ~= 0 then
            local hit, where, normal, ent = buffer.create(8), buffer.create(32), buffer.create(32), buffer.create(32)
            local state = call("SHAPETEST::GET_SHAPE_TEST_RESULT", "i32,buf,buf,buf,buf,b->u32", ray, hit, where, normal, ent, false)
            if state and buffer.readi32(hit, 0) ~= 0 then
                local e = string.sub(buffer.tostring(ent), 1, 16)
                if e ~= NO_HANDLE then return e end
            end
        end
    end
    return nil
end

-- Vault doors are left alone (they have their own mod).
-- vise-validate: model-hash
local VAULT = { ["0X88F8E77793317CE0"] = true, ["0XEE9320A659DC5F42"] = true }

-- Button presses are read through the game's own control actions, so a PlayStation pad counts
-- too (vise.input sees only XInput pads and the keyboard). Triangle is "enter vehicle" here; the
-- others are the game's interact / context controls. Hashes from VISE's ui_kit.
local ACTIONS = {
    { 0xF6BB7378, "interact" }, { 0x424BD2D2, "interact 2" }, { 0xB73BCA77, "context" },
    { 0xF19BE385, "context 2" }, { 0xCEFD9220, "enter vehicle" },
    { 0xFBD7B3E6, "menu alt" }, { 0xA4DB0458, "pad alt" }, { 0xD596CFB0, "menu extra" }, { 0x771D6E13, "pad extra" },
}
local was_down = {}
local function pressed()
    local hit = nil
    for _, a in ipairs(ACTIONS) do
        local ok, down = pcall(vise.native.call, "PAD::IS_CONTROL_PRESSED", "i32,u32->b", 0, a[1])
        down = ok and down == true
        if down and not was_down[a[1]] then hit = hit or a[2] end
        was_down[a[1]] = down
    end
    if not hit then
        local ok_p, pad = pcall(vise.input.pad_just_pressed, CFG.pad_button)
        local ok_k, key = pcall(vise.input.just_pressed, CFG.key)
        if ok_p and pad == true then hit = "pad " .. CFG.pad_button elseif ok_k and key == true then hit = "key " .. CFG.key end
    end
    return hit
end

-- ---------------------------------------------------------------------------------------
-- Finding the game's program in memory. Where it sits changes every launch. A game object's
-- fields point into the program; step back from there to the program's header and check it is
-- build 1.0.2.1 (size and build stamp).
local IMAGE_SIZE, IMAGE_STAMP = 184995840, 0x6AF783D4
local image_base, base_tries = nil, 0
local function u64(buf, off) return buffer.readu32(buf, off + 4) * 4294967296 + buffer.readu32(buf, off) end

local function header_below(hi, lo)
    if hi < 0x7FF0 or hi > 0x7FFF then return nil end
    local page = hi * 4294967296 + lo - lo % 65536
    for _ = 0, 2900 do
        local h = vise.memory.read(page, 0x40)
        if h and buffer.readu16(h, 0) == 0x5A4D then
            local pe = vise.memory.read(page + buffer.readu32(h, 0x3C), 0x60)
            if pe and buffer.readu32(pe, 0) == 0x4550 and buffer.readu32(pe, 8) == IMAGE_STAMP
                and buffer.readu32(pe, 0x50) == IMAGE_SIZE then
                return page
            end
            return nil
        end
        page -= 65536
    end
    return nil
end

local function find_image_base()
    local ok, inst = pcall(vise.native.call, "HUD::_UICONTROLLER_GET_MINIGAME_INSTANCE", "->u64")
    local at = ok and inst and tonumber(inst)
    local obj = at and at ~= 0 and vise.memory.read(at, 0x40)
    if not obj then return nil end
    for off = 0, 0x38, 8 do
        local hi, lo = buffer.readu32(obj, off + 4), buffer.readu32(obj, off)
        local base = header_below(hi, lo)
        if not base and hi > 0 and hi < 0x7FF0 then          -- a pointer to another object: try its first field
            local inner = vise.memory.read(hi * 4294967296 + lo, 8)
            if inner then base = header_below(buffer.readu32(inner, 4), buffer.readu32(inner, 0)) end
        end
        if base then return base end
    end
    return nil
end

-- Reading memory is slow through the script tool (hundreds of reads a second stall the game), so
-- the program is looked for at most twenty times per start, and everything below reads little.
local function program()
    if image_base then return image_base end
    if base_tries >= 20 then return nil end
    base_tries += 1
    image_base = find_image_base()
    say(image_base and string.format("game program found at 0x%X", image_base) or "game program not found yet")
    return image_base
end

-- ---------------------------------------------------------------------------------------
-- The snap gun minigame object (game build 1.0.2.1). It is recognised by its class table and
-- lives in a store shared with other objects; the store's list of marks says which places are
-- in use. Fields read here:
--   +0x980 how far the stick is from the spot   +0x984 how close counts
--   +0x9A4 the spot (picked at random each time) +0x9A8 the fill, 0..1   +0x9B4 bit 0x10 = on the spot
local RVA_SNAPGUN_CLASS = 0x064A9670
local RVA_SNAPGUN_STORE = 0x0A9B3F48
local mg = nil            -- { obj = address, slot = place } once found
local mg_look_in = 0

local function find_snapgun()
    local base = program()
    if not base then return nil end
    local pp = vise.memory.read(base + RVA_SNAPGUN_STORE, 8)
    local pool = pp and u64(pp, 0) or 0
    local head = pool ~= 0 and vise.memory.read(pool, 0x38)
    if not head then return nil end
    local storage, item = u64(head, 0), buffer.readu32(head, 8)
    if storage == 0 or item < 0x9B8 or item > 0x4000 then return nil end
    local marks_at, mask = u64(head, 0x28), buffer.readu32(head, 0x30)
    if marks_at == 0 or mask == 0 then return nil end
    local reads = 0
    for chunk = 0, 3 do
        local marks = vise.memory.read(marks_at + chunk * 1024, 1024)
        if not marks then break end
        for i = 0, 255 do
            local m, slot = buffer.readu32(marks, i * 4), chunk * 256 + i
            if bit32.band(m, mask) == mask and reads < 120 then
                reads += 1
                local top = vise.memory.read(storage + slot * item, 8)
                if top and u64(top, 0) - base == RVA_SNAPGUN_CLASS then
                    return { obj = storage + slot * item, slot = slot }
                end
            end
        end
    end
    return nil
end

local function read_snapgun()
    local b = mg and vise.memory.read(mg.obj + 0x980, 0x38)
    local top = mg and vise.memory.read(mg.obj, 8)
    if not b or not top or u64(top, 0) - image_base ~= RVA_SNAPGUN_CLASS then return nil end
    return {
        dist = buffer.readf32(b, 0x00), close = buffer.readf32(b, 0x04),
        spot = buffer.readf32(b, 0x24), fill = buffer.readf32(b, 0x28),
        on_spot = bit32.band(buffer.readu8(b, 0x34), 0x10) ~= 0,
    }
end

-- Steering the left ring with the game's own snap gun stick control: first once round the
-- circle (3 frames a direction) noting how far each direction is from the spot, then hold the
-- best one and keep nudging it closer.
local SNAP_LR, SNAP_UD = 0x91B52A34, 0x2732ADE4        -- INPUT_SNAPGUN_LR, INPUT_SNAPGUN_UD
local function feed(action, value)
    pcall(vise.native.call, "PAD::SET_CONTROL_VALUE_NEXT_FRAME", "i32,u32,f32->b", 0, action, value)
end
local steer = nil         -- { phase = "round"|"hold", frame, best, best_dist, angle, step }
local function steer_step(st)
    if not steer then
        steer = { phase = "round", frame = 0, best = 0, best_dist = 1e9, angle = 0, step = 0.15 }
    end
    if steer.phase == "round" then
        local dirs = 16
        local dir, sub = math.floor(steer.frame / 3), steer.frame % 3
        if dir > 0 and sub == 0 and st.dist < steer.best_dist then      -- what the previous direction gave
            steer.best_dist, steer.best = st.dist, (dir - 1) / dirs * 2 * math.pi
        end
        if dir >= dirs then
            steer.phase, steer.angle, steer.frame = "hold", steer.best, 0
            say(string.format("spot found near %.0f degrees of the stick (distance %.3f, counts within %.3f)", math.deg(steer.best), steer.best_dist, st.close))
        else
            steer.angle = dir / dirs * 2 * math.pi
            steer.frame += 1
        end
    else
        -- every 3 frames try a small nudge one way; keep it if it got closer, else turn round and shrink
        steer.frame += 1
        if steer.frame % 3 == 0 and not st.on_spot then
            if st.dist < steer.best_dist then
                steer.best_dist, steer.best = st.dist, steer.angle
            else
                steer.angle = steer.best
                steer.step = -steer.step * 0.7
            end
            if math.abs(steer.step) > 0.01 then steer.angle = steer.best + steer.step end
        end
    end
    feed(SNAP_LR, math.sin(steer.angle))
    feed(SNAP_UD, math.cos(steer.angle))
end

-- ---------------------------------------------------------------------------------------
local ahead_door, ahead_at = nil, -100   -- the locked door last seen ahead, and when
local door_id = nil                      -- the door being worked on (nil = waiting)
local started, last_press, press_n = 0, 0, 0
local now, since_scan = 0, 0

vise.on_tick(function(dt)
    if not vise.native.available() then return end
    now += dt
    since_scan += dt * 1000

    if since_scan >= CFG.scan_ms then
        since_scan = 0
        local me = call("PLAYER::PLAYER_PED_ID", "->h")
        if me and me ~= NO_HANDLE then
            local px, py, pz = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", me, false)
            local ent = px and facing(me, px, py, pz)
            local model = ent and call("ENTITY::GET_ENTITY_MODEL", "h->u64", ent)
            if ent and not (model and VAULT[string.upper(model)]) then
                local id = door_of(ent)
                if id and id ~= NO_DOOR and call("OBJECT::_IS_LOCKED_DOOR", "u64->b", id) == true then
                    ahead_door, ahead_at = id, now
                end
            end
        end
        -- the minigame was finished, or the door was opened some other way
        if door_id and call("OBJECT::_IS_LOCKED_DOOR", "u64->b", door_id) ~= true then
            say("door no longer locked; done")
            door_id, mg, steer = nil, nil, nil
        end
    end

    local press = pressed()

    -- Waiting: the use button pressed while a locked door is right ahead is taken as the start
    -- (the script cannot see the USE SNAP GUN prompt itself).
    if not door_id then
        if press and ahead_door and now - ahead_at < 1.0 then
            door_id, started, last_press, press_n = ahead_door, now, now, 0
            mg, steer, mg_look_in, base_tries = nil, nil, 0, 0
            say("snap gun started by " .. press)
        end
        return
    end

    if not mg then
        mg_look_in -= dt
        if mg_look_in <= 0 then
            mg_look_in = 0.25
            local ok, found = pcall(find_snapgun)
            if ok and found then
                mg = found
                say(string.format("snap gun minigame found (place %d)", found.slot))
            elseif not ok then
                say("looking for the minigame failed: " .. tostring(found))
            end
        end
    end
    local st = mg and read_snapgun()
    if mg and not st then
        say("the minigame has gone")
        mg, steer = nil, nil
    end
    if st then
        steer_step(st)
        if press and now - started >= CFG.settle_s and now - last_press >= CFG.press_gap_s then
            last_press = now
            press_n += 1
            -- the plugin acts on this line: keep "seen (handed to the press helper)" as it is
            say(string.format("%6.2f s  press %d seen (handed to the press helper): on the spot = %s, distance %.3f, fill %.3f",
                now, press_n, tostring(st.on_spot), st.dist, st.fill))
        end
    end
    if now - started > CFG.give_up_s then
        say("no unlock in " .. CFG.give_up_s .. " s; waiting again")
        door_id, mg, steer = nil, nil, nil
    end
end)

say("ready: after USE SNAP GUN, press triangle a few times")
