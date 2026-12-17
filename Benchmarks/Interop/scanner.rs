use std::ffi::{c_int, c_void};

extern "C" {
    fn memchr(bytes: *const c_void, c: c_int, count: usize) -> *const c_void;
}

/// # Safety
/// The caller supplies disjoint, valid input and output buffers for this call.
#[no_mangle]
pub unsafe extern "C" fn find_lines(
    bytes: *const u8,
    count: usize,
    offsets: *mut u16,
    capacity: usize,
) -> usize {
    if count > 65_536 || capacity < count {
        return usize::MAX;
    }
    let (mut cursor, mut found) = (0, 0);
    while cursor < count {
        let p = memchr(bytes.add(cursor).cast(), 10, count - cursor);
        if p.is_null() {
            break;
        }
        let index = p.cast::<u8>().offset_from(bytes) as usize;
        offsets.add(found).write(index as u16);
        found += 1;
        cursor = index + 1;
    }
    found
}

use serde::Deserialize;
use std::borrow::Cow;

#[derive(Deserialize)]
struct Packet<'a> {
    #[serde(borrow)]
    method: Cow<'a, str>,
    #[serde(borrow)]
    params: Params<'a>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Params<'a> {
    #[serde(borrow)]
    thread_id: Cow<'a, str>,
    #[serde(borrow)]
    turn_id: Cow<'a, str>,
    #[serde(borrow)]
    item_id: Cow<'a, str>,
    #[serde(borrow)]
    delta: Cow<'a, str>,
}

/// # Safety
/// The caller supplies disjoint buffers for count input bytes, capacity output bytes and five ends.
#[no_mangle]
pub unsafe extern "C" fn read_delta(
    bytes: *const u8,
    count: usize,
    out: *mut u8,
    capacity: usize,
    ends: *mut usize,
) -> bool {
    if count == 0 || count > capacity {
        return false;
    }
    let data = std::slice::from_raw_parts(bytes, count);
    let Ok(packet) = serde_json::from_slice::<Packet>(data) else {
        return false;
    };
    let p = packet.params;
    let fields = [packet.method, p.thread_id, p.turn_id, p.item_id, p.delta];
    let mut pos = 0;
    for (index, field) in fields.iter().enumerate() {
        if field.len() > capacity - pos {
            return false;
        }
        std::ptr::copy_nonoverlapping(field.as_ptr(), out.add(pos), field.len());
        pos += field.len();
        ends.add(index).write(pos);
    }
    true
}
