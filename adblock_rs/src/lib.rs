use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::ptr;
use std::slice;

use adblock::lists::{FilterSet, ParseOptions};
use adblock::request::Request;
use adblock::Engine;

pub struct CleanAdblockEngine {
    engine: Engine,
}

#[repr(C)]
pub struct CleanNetworkResult {
    pub should_block: bool,
    pub important: bool,
    pub redirect: *mut c_char,
    pub rewritten_url: *mut c_char,
}

fn opt_string_to_c(opt: Option<String>) -> *mut c_char {
    match opt {
        Some(s) if !s.is_empty() => match CString::new(s) {
            Ok(cs) => cs.into_raw(),
            Err(_) => ptr::null_mut(),
        },
        _ => ptr::null_mut(),
    }
}

#[no_mangle]
pub unsafe extern "C" fn clean_adblock_create_from_rules(
    rules_utf8: *const c_char,
    len: usize,
    out_rule_count: *mut u64,
) -> *mut CleanAdblockEngine {
    if rules_utf8.is_null() {
        return ptr::null_mut();
    }
    let bytes = slice::from_raw_parts(rules_utf8 as *const u8, len);
    let text = match std::str::from_utf8(bytes) {
        Ok(s) => s,
        Err(_) => return ptr::null_mut(),
    };

    let mut rule_count: u64 = 0;
    for line in text.lines() {
        let trimmed = line.trim();
        if !trimmed.is_empty() && !trimmed.starts_with('!') && !trimmed.starts_with('[') {
            rule_count += 1;
        }
    }
    if !out_rule_count.is_null() {
        *out_rule_count = rule_count;
    }

    let mut filter_set = FilterSet::new(false);
    filter_set.add_filter_list(text.to_string(), ParseOptions::default());
    let engine = Engine::new_with_filter_set(filter_set);
    Box::into_raw(Box::new(CleanAdblockEngine { engine }))
}

#[no_mangle]
pub unsafe extern "C" fn clean_adblock_create_from_dat(
    data: *const u8,
    len: usize,
) -> *mut CleanAdblockEngine {
    if data.is_null() || len == 0 {
        return ptr::null_mut();
    }
    let bytes = slice::from_raw_parts(data, len);
    let mut engine = Engine::default();
    if engine.deserialize(bytes).is_err() {
        return ptr::null_mut();
    }
    Box::into_raw(Box::new(CleanAdblockEngine { engine }))
}

#[no_mangle]
pub unsafe extern "C" fn clean_adblock_destroy(engine: *mut CleanAdblockEngine) {
    if !engine.is_null() {
        drop(Box::from_raw(engine));
    }
}

#[no_mangle]
pub unsafe extern "C" fn clean_adblock_check_network(
    engine: *const CleanAdblockEngine,
    url: *const c_char,
    source_url: *const c_char,
    request_type: *const c_char,
    method: *const c_char,
) -> CleanNetworkResult {
    let empty = CleanNetworkResult {
        should_block: false,
        important: false,
        redirect: ptr::null_mut(),
        rewritten_url: ptr::null_mut(),
    };

    if engine.is_null() || url.is_null() || source_url.is_null() || request_type.is_null() {
        return empty;
    }

    let url_str = match CStr::from_ptr(url).to_str() {
        Ok(s) => s,
        Err(_) => return empty,
    };
    let source_str = match CStr::from_ptr(source_url).to_str() {
        Ok(s) => s,
        Err(_) => return empty,
    };
    let type_str = match CStr::from_ptr(request_type).to_str() {
        Ok(s) => s,
        Err(_) => return empty,
    };
    let method_str = if method.is_null() {
        "get"
    } else {
        CStr::from_ptr(method).to_str().unwrap_or("get")
    };

    let req = match Request::new(url_str, source_str, type_str, method_str) {
        Ok(r) => r,
        Err(_) => return empty,
    };

    let res = (&*engine).engine.check_network_request(&req);
    CleanNetworkResult {
        should_block: res.should_block(),
        important: res.important,
        redirect: opt_string_to_c(res.redirect),
        rewritten_url: opt_string_to_c(res.rewritten_url),
    }
}

#[no_mangle]
pub unsafe extern "C" fn clean_adblock_free_network_result(result: CleanNetworkResult) {
    if !result.redirect.is_null() {
        drop(CString::from_raw(result.redirect));
    }
    if !result.rewritten_url.is_null() {
        drop(CString::from_raw(result.rewritten_url));
    }
}

#[no_mangle]
pub unsafe extern "C" fn clean_adblock_cosmetic_css(
    engine: *const CleanAdblockEngine,
    url: *const c_char,
) -> *mut c_char {
    if engine.is_null() || url.is_null() {
        return ptr::null_mut();
    }
    let url_str = match CStr::from_ptr(url).to_str() {
        Ok(s) => s,
        Err(_) => return ptr::null_mut(),
    };

    let resources = (&*engine).engine.url_cosmetic_resources(url_str);
    if resources.hide_selectors.is_empty() {
        return ptr::null_mut();
    }

    let mut css = String::new();
    let mut first = true;
    for sel in &resources.hide_selectors {
        if sel.is_empty() {
            continue;
        }
        if !first {
            css.push_str(",\n");
        }
        css.push_str(sel);
        first = false;
    }
    if css.is_empty() {
        return ptr::null_mut();
    }
    css.push_str(" { display: none !important; visibility: hidden !important; }\n");

    match CString::new(css) {
        Ok(cs) => cs.into_raw(),
        Err(_) => ptr::null_mut(),
    }
}

#[no_mangle]
pub unsafe extern "C" fn clean_adblock_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        drop(CString::from_raw(ptr));
    }
}
