//! Snap gun press helper (game build 1.0.2.1 only). Loaded by VISE as a plain ASI plugin.
//!
//! While the game's own snap gun minigame is open and the left ring is on the spot, a press of
//! triangle (as seen by snapgun_quick.luau) is written into the minigame as one press, the same two values the
//! game's own press routine writes: the time of the press and the "pressed" mark.  The ring fill is
//! also moved up so that 3 to 6 presses open the lock, and three small changes in the game's code
//! (in memory only) make both rings show the triangle picture.  Nothing is written unless the
//! object is the snap gun minigame of exactly this game build and the bytes to change are exactly
//! the expected ones.  The press is signalled by the script through a line in vise.log.
#![allow(non_snake_case, clippy::missing_safety_doc)]

use std::ffi::c_void;
use std::io::Write;

type H = *mut c_void;

#[link(name = "kernel32")]
extern "system" {
    fn CreateThread(a: *mut c_void, s: usize, f: extern "system" fn(*mut c_void) -> u32, p: *mut c_void, fl: u32, id: *mut u32) -> H;
    fn Sleep(ms: u32);
    fn GetCurrentProcess() -> H;
    fn ReadProcessMemory(p: H, at: *const c_void, buf: *mut c_void, n: usize, got: *mut usize) -> i32;
    fn WriteProcessMemory(p: H, at: *mut c_void, buf: *const c_void, n: usize, put: *mut usize) -> i32;
    fn VirtualQuery(at: *const c_void, info: *mut Mbi, n: usize) -> usize;
    fn GetModuleFileNameW(m: H, buf: *mut u16, n: u32) -> u32;
    fn DisableThreadLibraryCalls(m: H) -> i32;
    fn VirtualProtect(at: *mut c_void, n: usize, new: u32, old: *mut u32) -> i32;
    fn FlushInstructionCache(p: H, at: *const c_void, n: usize) -> i32;
}

#[repr(C)]
struct Mbi {
    base: usize,
    alloc_base: usize,
    alloc_protect: u32,
    part: u16,
    _pad: u16,
    size: usize,
    state: u32,
    protect: u32,
    kind: u32,
}

const GAME_TIMESTAMP: u32 = 0x6AF7_83D4;
const GAME_IMAGE_SIZE: u32 = 184_995_840;
const RVA_CLASS: u64 = 0x064A_9670; // the snap gun minigame's function list
const RVA_STORE: u64 = 0x0A9B_3F48; // pointer to the store its object is kept in
const RVA_TIME: u64 = 0x0ABB_EF40; // the game clock its press routine copies
const OFF_PRESSED: u64 = 0x999;
const OFF_FILL: u64 = 0x9A8;
const OFF_PRESS_TIME: u64 = 0x9AC;
const OFF_FLAGS: u64 = 0x9B4; // bit 0x10: the ring is on the spot

unsafe fn rd<T: Copy + Default>(at: u64) -> Option<T> {
    let mut v = T::default();
    let mut got = 0usize;
    let n = std::mem::size_of::<T>();
    let ok = ReadProcessMemory(GetCurrentProcess(), at as *const c_void, &mut v as *mut T as *mut c_void, n, &mut got);
    (ok != 0 && got == n).then_some(v)
}
unsafe fn wr<T: Copy>(at: u64, v: T) -> bool {
    let mut put = 0usize;
    let n = std::mem::size_of::<T>();
    WriteProcessMemory(GetCurrentProcess(), at as *mut c_void, &v as *const T as *const c_void, n, &mut put) != 0 && put == n
}

unsafe fn is_game(base: u64) -> bool {
    if rd::<u16>(base) != Some(0x5A4D) {
        return false;
    }
    let Some(pe) = rd::<u32>(base + 0x3C) else { return false };
    if pe > 0x1000 || rd::<u32>(base + pe as u64) != Some(0x0000_4550) {
        return false;
    }
    rd::<u32>(base + pe as u64 + 8) == Some(GAME_TIMESTAMP) && rd::<u32>(base + pe as u64 + 0x50) == Some(GAME_IMAGE_SIZE)
}

/// The game program in this process: the start of a mapping that carries its header.
unsafe fn find_game() -> Option<u64> {
    let mut at: usize = 0x10000;
    let mut info: Mbi = std::mem::zeroed();
    while at < 0x7FFF_FFFF_0000 {
        if VirtualQuery(at as *const c_void, &mut info, std::mem::size_of::<Mbi>()) == 0 {
            break;
        }
        if info.state == 0x1000 && info.base & 0xFFFF == 0 && is_game(info.base as u64) {
            return Some(info.base as u64);
        }
        at = info.base + info.size.max(0x1000);
    }
    None
}

/// Triangle on both rings.  The game's "open the snap gun rings" routine picks the picture for
/// each ring: the left stick picture (17) for ring 0 and the picture of whatever button the press is
/// mapped to for ring 1.  Three small changes in that routine make it pick the triangle picture (33,
/// from the game's own button-to-picture table) for both.  Each change is made only when the bytes
/// there are exactly the ones of this game build.  Returns how many of the three are in place.
unsafe fn triangle_icons(base: u64) -> u32 {
    const CHANGES: [(u64, &[u8], &[u8]); 3] = [
        (0x0227_2118, &[0x8B, 0x7C, 0x24, 0x50], &[0x6A, 0x21, 0x5F, 0x90]), // ring 1: picture = 33
        (0x0227_2171, &[0x0F, 0xB6, 0xC3], &[0x31, 0xC0, 0x90]),             // ring 0: same picture for either stick layout
        (0x0227_2179, &[0x44, 0x8D, 0x44, 0xC0, 0x11], &[0x44, 0x8D, 0x44, 0xC0, 0x21]), // ring 0: picture = 33
    ];
    let mut done = 0;
    for (rva, was, now) in CHANGES {
        let at = base + rva;
        let mut have = [0u8; 5];
        let mut got = 0usize;
        if ReadProcessMemory(GetCurrentProcess(), at as *const c_void, have.as_mut_ptr() as *mut c_void, was.len(), &mut got) == 0 || got != was.len() {
            continue;
        }
        if &have[..was.len()] == now {
            done += 1;
            continue;
        }
        if &have[..was.len()] != was {
            continue;
        }
        let mut old = 0u32;
        if VirtualProtect(at as *mut c_void, now.len(), 0x40, &mut old) == 0 {
            continue;
        }
        std::ptr::copy_nonoverlapping(now.as_ptr(), at as *mut u8, now.len());
        let mut back = 0u32;
        VirtualProtect(at as *mut c_void, now.len(), old, &mut back);
        FlushInstructionCache(GetCurrentProcess(), at as *const c_void, now.len());
        done += 1;
    }
    done
}

unsafe fn find_minigame(base: u64) -> Option<u64> {
    let store = rd::<u64>(base + RVA_STORE)?;
    if store == 0 {
        return None;
    }
    let storage = rd::<u64>(store)?;
    let item = rd::<u32>(store + 8)? as u64;
    let marks = rd::<u64>(store + 0x28)?;
    let mask = rd::<u32>(store + 0x30)?;
    if storage == 0 || marks == 0 || mask == 0 || !(0xA00..=0x10000).contains(&item) {
        return None;
    }
    for place in 0..1024u64 {
        let Some(m) = rd::<u32>(marks + place * 4) else { break };
        if m & mask == mask {
            let obj = storage + place * item;
            if rd::<u64>(obj) == Some(base + RVA_CLASS) {
                return Some(obj);
            }
        }
    }
    None
}

struct Log(Option<std::fs::File>, u32);
impl Log {
    fn say(&mut self, s: &str) {
        if self.1 >= 2000 {
            return;
        }
        self.1 += 1;
        if let Some(f) = self.0.as_mut() {
            let _ = writeln!(f, "{s}");
            let _ = f.flush();
        }
    }
}

static mut SELF: usize = 0;

extern "system" fn worker(_: *mut c_void) -> u32 {
    unsafe {
        let mut name = [0u16; 600];
        let n = GetModuleFileNameW(SELF as H, name.as_mut_ptr(), 600) as usize;
        let path = String::from_utf16_lossy(&name[..n]);
        let log_path = std::path::Path::new(&path).with_extension("log");
        let mut log = Log(std::fs::File::create(log_path).ok(), 0);
        log.say("snap gun press helper 3 loaded");

        // The script (snapgun_quick.luau) sees the triangle press through the game's own controls,
        // whatever kind of controller it is, and writes one line per press to vise.log.  That line
        // is the signal: this helper follows the end of the log.
        let vise_log = std::path::Path::new(&path).parent().and_then(|d| d.parent()).map(|d| d.join("vise.log"));
        let (mut base, mut look_in, mut at_byte, mut carry) = (None, 0u32, 0u64, Vec::<u8>::new());
        let mut presses = 0u32;
        let (mut count, mut need) = (0u32, 0u32);
        let (mut icons, mut icon_wait, mut icon_tries) = (0u32, 0u32, 0u32);
        let mut first = true;
        loop {
            Sleep(5);
            if base.is_none() {
                if look_in == 0 {
                    look_in = 400;
                    base = find_game();
                    if let Some(b) = base {
                        log.say(&format!("game program found at {b:#X}"));
                    }
                } else {
                    look_in -= 1;
                }
                continue;
            }
            let b = base.unwrap();

            // the game's code may not be in place the moment its header is, so this is tried again
            // every 2 s until all three changes are in
            if icons < 3 {
                if icon_wait == 0 {
                    icon_wait = 400;
                    let n = triangle_icons(b);
                    if n != icons || icon_tries == 0 {
                        log.say(&format!("triangle pictures for the rings: {n} of 3 changes in place"));
                    }
                    icons = n;
                    icon_tries += 1;
                } else {
                    icon_wait -= 1;
                }
            }

            let mut pending = 0u32;
            if let Some(p) = vise_log.as_ref() {
                let len = std::fs::metadata(p).map(|m| m.len()).unwrap_or(0);
                if first {
                    first = false;
                    at_byte = len; // presses from before this point are not replayed
                    log.say(&format!("following {} from byte {len}", p.display()));
                }
                if len < at_byte {
                    at_byte = 0;
                    carry.clear();
                }
                if len > at_byte {
                    use std::io::{Read, Seek, SeekFrom};
                    if let Ok(mut f) = std::fs::File::open(p) {
                        let mut buf = vec![0u8; (len - at_byte).min(1 << 20) as usize];
                        if f.seek(SeekFrom::Start(at_byte)).is_ok() {
                            if let Ok(n) = f.read(&mut buf) {
                                at_byte += n as u64;
                                carry.extend_from_slice(&buf[..n]);
                            }
                        }
                    }
                    while let Some(end) = carry.iter().position(|&c| c == b'\n') {
                        let line: Vec<u8> = carry.drain(..=end).collect();
                        let line = String::from_utf8_lossy(&line);
                        if line.contains("[snapgun]") && line.contains("seen (handed to the press helper)") {
                            pending += 1;
                        }
                    }
                    if carry.len() > 1 << 16 {
                        carry.clear();
                    }
                }
            }
            if pending == 0 {
                continue;
            }
            if !is_game(b) {
                base = None;
                continue;
            }
            let Some(obj) = find_minigame(b) else { continue };
            let (Some(flags), Some(fill), Some(now)) = (rd::<u8>(obj + OFF_FLAGS), rd::<f32>(obj + OFF_FILL), rd::<u32>(b + RVA_TIME)) else { continue };
            if flags & 0x10 == 0 {
                log.say(&format!("press with the ring off the spot (fill {fill:.3}); nothing written"));
                continue;
            }
            // checked again right before writing: still the snap gun minigame
            if rd::<u64>(obj) != Some(b + RVA_CLASS) {
                continue;
            }
            // A new attempt (empty rings) draws how many presses it will take: 3 to 6.
            if fill < 0.03 || need == 0 {
                count = 0;
                need = 3 + (now / 7) % 4;
                log.say(&format!("new attempt: {need} presses will open it"));
            }
            count += pending;
            let ok = wr::<u32>(obj + OFF_PRESS_TIME, now) && wr::<u8>(obj + OFF_PRESSED, 1);
            // The game's own fill after one press is small (about 14 presses for a full ring), so
            // the fill is also moved up to this press's share; the game's logic adds the last bit
            // and finishes the minigame itself.
            let want = if count >= need { 0.96 } else { count as f32 / need as f32 - 0.08 };
            let mut lifted = false;
            for _ in 0..3 {
                match rd::<f32>(obj + OFF_FILL) {
                    Some(f) if f < want - 0.01 && f < 1.0 && rd::<u64>(obj) == Some(b + RVA_CLASS) => {
                        lifted |= wr::<f32>(obj + OFF_FILL, want);
                        Sleep(20);
                    }
                    _ => break,
                }
            }
            presses += 1;
            log.say(&format!("press {presses} ({count} of {need}): written = {ok}, fill {fill:.3} -> {want:.3} (moved up = {lifted})"));
        }
    }
}

#[no_mangle]
pub unsafe extern "system" fn DllMain(module: H, reason: u32, _: *mut c_void) -> i32 {
    if reason == 1 {
        SELF = module as usize;
        DisableThreadLibraryCalls(module);
        CreateThread(std::ptr::null_mut(), 0, worker, std::ptr::null_mut(), 0, std::ptr::null_mut());
    }
    1
}
