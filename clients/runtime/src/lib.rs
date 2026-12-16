//! Connection-scoped observation and command state. Pixel ownership stays in Swift.
use std::collections::{HashMap, VecDeque};
use std::ffi::{CStr, c_char};

#[derive(Clone, Copy, PartialEq, Eq)]
enum Phase {
    Begun,
    Ready,
    Running,
}

#[derive(Default)]
pub struct Session {
    frames: VecDeque<u32>,
    commands: HashMap<String, (u32, Phase)>,
    latest: Option<u32>,
    generation: u64,
}

impl Session {
    pub fn observe(&mut self, seq: u32, generation: u64) -> bool {
        if self.latest.is_some_and(|s| s >= seq) || generation < self.generation {
            return false;
        }
        if generation != self.generation {
            self.frames.clear();
            // Sequence zero identifies a frameless operation such as a URL handoff.
            self.commands.retain(|_, (basis, _)| *basis == 0);
            self.generation = generation;
        }
        self.latest = Some(seq);
        if self.frames.len() == 64 {
            self.frames.pop_front();
        }
        self.frames.push_back(seq);
        true
    }

    pub fn cancel(&mut self) {
        self.commands.clear();
    }

    fn transition(&mut self, id: &str, seq: u32, op: u8) -> bool {
        use Phase::*;
        match op {
            0 if !id.is_empty()
                && !self.commands.contains_key(id)
                && (seq == 0 || self.latest.is_none() || self.frames.contains(&seq)) =>
            {
                self.commands.insert(id.to_owned(), (seq, Begun));
                true
            }
            1 | 2 | 3 | 7 => {
                let Some((basis, phase)) = self.commands.get_mut(id) else {
                    return false;
                };
                if *basis != seq {
                    return false;
                }
                match op {
                    1 if *phase == Begun => *phase = Ready,
                    2 if *phase == Ready => *phase = Running,
                    3 => return self.commands.remove(id).is_some(),
                    7 => return *phase == Begun,
                    _ => return false,
                }
                true
            }
            _ => false,
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn ff_new() -> *mut Session {
    Box::into_raw(Box::default())
}

/// # Safety
/// Pass the live handle from ff_new exactly once. Do not call concurrently.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ff_free(handle: *mut Session) {
    if !handle.is_null() {
        drop(unsafe { Box::from_raw(handle) });
    }
}

/// # Safety
/// The handle is owned by one serialized Swift session. id is a borrowed
/// null-terminated UTF-8 string for command operations, never retained.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ff_transition(
    handle: *mut Session,
    op: u8,
    seq: u32,
    generation: u64,
    id: *const c_char,
) -> bool {
    let Some(s) = (unsafe { handle.as_mut() }) else {
        return false;
    };
    match op {
        4 => {
            s.cancel();
            true
        }
        5 => s.observe(seq, generation),
        6 => s.frames.contains(&seq),
        _ if !id.is_null() => unsafe { CStr::from_ptr(id) }
            .to_str()
            .is_ok_and(|key| s.transition(key, seq, op)),
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn generation_and_eviction() {
        let mut s = Session::default();
        for n in 1..=65 {
            assert!(s.observe(n, 1));
        }
        assert!(!s.frames.contains(&1));
        assert!(!s.observe(64, 1));
        assert!(s.observe(66, 2));
        assert!(!s.frames.contains(&65));
        assert!(!s.observe(67, 1));
    }
    #[test]
    fn preview_and_end_require_matching_frame_and_phase() {
        let mut s = Session::default();
        assert!(!s.transition("a", 4, 7));
        assert!(s.transition("a", 4, 0));
        assert!(s.transition("a", 4, 7));
        assert!(!s.transition("a", 5, 7));
        assert!(!s.transition("a", 5, 3));
        assert!(s.transition("a", 4, 1));
        assert!(!s.transition("a", 4, 7));
        assert!(s.transition("a", 4, 2));
        assert!(!s.transition("a", 0, 3));
        assert!(s.transition("a", 4, 3));
        assert!(!s.transition("a", 4, 3));
    }

    #[test]
    fn display_change_revokes_only_frame_bound_commands() {
        let mut s = Session::default();
        assert!(s.observe(3, 1));
        assert!(s.transition("a", 3, 0));
        assert!(s.transition("b", 0, 0));
        assert!(!s.observe(3, 2));
        assert!(s.transition("a", 3, 7));
        assert!(s.observe(4, 2));
        assert!(!s.transition("a", 3, 1));
        assert!(!s.transition("a", 3, 0));
        assert!(s.transition("a", 4, 0));
        assert!(!s.transition("a", 3, 3));
        assert!(s.transition("a", 4, 7));
        assert!(s.transition("b", 0, 1));
        assert!(s.transition("b", 0, 2));
    }

    #[test]
    fn cancellation_and_single_dispatch() {
        let mut s = Session::default();
        assert!(s.transition("a", 2, 0));
        assert!(!s.transition("a", 3, 1));
        assert!(s.transition("a", 2, 1));
        assert!(s.transition("a", 2, 2));
        assert!(!s.transition("a", 2, 2));
        assert!(s.transition("a", 2, 3));
        assert!(s.transition("b", 3, 0));
        s.cancel();
        assert!(!s.transition("b", 3, 1));
    }
}
