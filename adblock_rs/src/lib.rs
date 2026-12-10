use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::ptr;
use std::slice;

use adblock::cosmetic_filter_cache::ProceduralOrActionFilter;
use adblock::lists::{FilterSet, ParseOptions};
use adblock::request::Request;
use adblock::resources::Resource;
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

#[repr(C)]
pub struct CleanCosmeticResources {
    pub hide_css: *mut c_char,
    pub injected_script: *mut c_char,
    pub procedural_json: *mut c_char,
    pub generichide: bool,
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

fn build_cosmetic_css_and_procedural(
    hide_selectors: &std::collections::HashSet<String>,
    procedural_actions: &std::collections::HashSet<String>,
) -> (String, String) {
    let mut css = String::new();
    // Emit each selector as an individual CSS rule so a single browser-unsupported
    // selector can NEVER invalidate the rest of the stylesheet (CSS spec drops
    // an entire selector list if any one comma-separated selector is invalid).
    for sel in hide_selectors {
        let trimmed = sel.trim();
        if trimmed.is_empty() {
            continue;
        }
        css.push_str(trimmed);
        css.push_str(" { display: none !important; visibility: hidden !important; }\n");
    }

    // Separate pure-CSS `:style(...)` rules (which go straight into the
    // stylesheet) from runtime procedural rules (`:has-text`, `:upward`,
    // `:remove`, etc.) which are returned as a JSON array for the renderer's
    // MutationObserver.
    let mut non_css_procedural: Vec<&str> = Vec::new();
    for action_json in procedural_actions {
        if let Ok(parsed) = serde_json::from_str::<ProceduralOrActionFilter>(action_json) {
            if let Some((selector, style)) = parsed.as_css() {
                if !selector.is_empty() && !style.is_empty() {
                    css.push_str(&selector);
                    css.push_str(" { ");
                    css.push_str(&style);
                    css.push_str(" }\n");
                }
                continue;
            }
        }
        non_css_procedural.push(action_json.as_str());
    }

    let procedural_json = if non_css_procedural.is_empty() {
        String::new()
    } else {
        let mut arr = String::from("[");
        for (i, item) in non_css_procedural.iter().enumerate() {
            if i > 0 {
                arr.push(',');
            }
            arr.push_str(item);
        }
        arr.push(']');
        arr
    };

    (css, procedural_json)
}

fn wrap_injected_script(raw_script: &str) -> Option<String> {
    if raw_script.is_empty() {
        return None;
    }
    // uBlock Origin scriptlets (safe-self.fn, prevent-xhr, prevent-fetch,
    // json-prune, set-constant, etc.) expect `scriptletGlobals` to be defined
    // in the enclosing scope. Wrapping in an IIFE also keeps helper functions
    // out of `window`.
    let mut out = String::with_capacity(raw_script.len() + 64);
    out.push_str("(() => {\nconst scriptletGlobals = {};\n");
    out.push_str(raw_script);
    out.push_str("\n})();\n");
    Some(out)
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
pub unsafe extern "C" fn clean_adblock_load_resources_json(
    engine: *mut CleanAdblockEngine,
    json_utf8: *const u8,
    len: usize,
) -> u64 {
    if engine.is_null() || json_utf8.is_null() || len == 0 {
        return 0;
    }
    let bytes = slice::from_raw_parts(json_utf8, len);
    let resources: Vec<Resource> = match serde_json::from_slice(bytes) {
        Ok(r) => r,
        Err(_) => return 0,
    };
    let count = resources.len() as u64;
    (&mut *engine).engine.use_resources(resources);
    count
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
pub unsafe extern "C" fn clean_adblock_get_csp_directives(
    engine: *const CleanAdblockEngine,
    url: *const c_char,
    source_url: *const c_char,
    request_type: *const c_char,
    method: *const c_char,
) -> *mut c_char {
    if engine.is_null() || url.is_null() || source_url.is_null() || request_type.is_null() {
        return ptr::null_mut();
    }

    let url_str = match CStr::from_ptr(url).to_str() {
        Ok(s) => s,
        Err(_) => return ptr::null_mut(),
    };
    let source_str = match CStr::from_ptr(source_url).to_str() {
        Ok(s) => s,
        Err(_) => return ptr::null_mut(),
    };
    let type_str = match CStr::from_ptr(request_type).to_str() {
        Ok(s) => s,
        Err(_) => return ptr::null_mut(),
    };
    let method_str = if method.is_null() {
        "get"
    } else {
        CStr::from_ptr(method).to_str().unwrap_or("get")
    };

    let req = match Request::new(url_str, source_str, type_str, method_str) {
        Ok(r) => r,
        Err(_) => return ptr::null_mut(),
    };

    opt_string_to_c((&*engine).engine.get_csp_directives(&req))
}

#[no_mangle]
pub unsafe extern "C" fn clean_adblock_cosmetic_resources(
    engine: *const CleanAdblockEngine,
    url: *const c_char,
) -> CleanCosmeticResources {
    let empty = CleanCosmeticResources {
        hide_css: ptr::null_mut(),
        injected_script: ptr::null_mut(),
        procedural_json: ptr::null_mut(),
        generichide: false,
    };
    if engine.is_null() || url.is_null() {
        return empty;
    }
    let url_str = match CStr::from_ptr(url).to_str() {
        Ok(s) => s,
        Err(_) => return empty,
    };

    let resources = (&*engine).engine.url_cosmetic_resources(url_str);
    let (css, procedural) = build_cosmetic_css_and_procedural(
        &resources.hide_selectors,
        &resources.procedural_actions,
    );
    let script = wrap_injected_script(&resources.injected_script);

    CleanCosmeticResources {
        hide_css: opt_string_to_c(if css.is_empty() { None } else { Some(css) }),
        injected_script: opt_string_to_c(script),
        procedural_json: opt_string_to_c(if procedural.is_empty() {
            None
        } else {
            Some(procedural)
        }),
        generichide: resources.generichide,
    }
}

#[no_mangle]
pub unsafe extern "C" fn clean_adblock_free_cosmetic_resources(resources: CleanCosmeticResources) {
    if !resources.hide_css.is_null() {
        drop(CString::from_raw(resources.hide_css));
    }
    if !resources.injected_script.is_null() {
        drop(CString::from_raw(resources.injected_script));
    }
    if !resources.procedural_json.is_null() {
        drop(CString::from_raw(resources.procedural_json));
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
    let (css, _) = build_cosmetic_css_and_procedural(
        &resources.hide_selectors,
        &resources.procedural_actions,
    );
    opt_string_to_c(if css.is_empty() { None } else { Some(css) })
}

#[no_mangle]
pub unsafe extern "C" fn clean_adblock_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        drop(CString::from_raw(ptr));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

    #[test]
    fn bundled_filters_and_resources_smoke_test() {
        let dat_path = Path::new("../filters/filters.dat");
        let res_path = Path::new("../filters/resources.json");
        if !dat_path.exists() || !res_path.exists() {
            return;
        }
        let dat = std::fs::read(dat_path).unwrap();
        let res_json = std::fs::read(res_path).unwrap();
        let mut engine = Engine::default();
        engine.deserialize(&dat).unwrap();
        let resources: Vec<Resource> = serde_json::from_slice(&res_json).unwrap();
        let res_count = resources.len();
        engine.use_resources(resources);
        assert!(res_count > 150, "expected >150 resources, got {res_count}");

        // 1. YouTube should get both cosmetic CSS and injected scriptlets.
        let yt = engine.url_cosmetic_resources("https://www.youtube.com/watch?v=dQw4w9WgXcQ");
        assert!(
            !yt.hide_selectors.is_empty(),
            "expected YouTube hide_selectors"
        );
        assert!(
            !yt.injected_script.is_empty(),
            "expected YouTube injected_script scriptlets"
        );
        println!(
            "YouTube: {} hide_selectors, {} procedural, {} bytes injected_script",
            yt.hide_selectors.len(),
            yt.procedural_actions.len(),
            yt.injected_script.len()
        );

        // 2. X / Reddit should get cosmetic/scriptlet coverage.
        let x_res = engine.url_cosmetic_resources("https://x.com/home");
        let reddit_res = engine.url_cosmetic_resources("https://www.reddit.com/");
        println!(
            "X: {} hide, {} bytes script | Reddit: {} hide, {} bytes script",
            x_res.hide_selectors.len(),
            x_res.injected_script.len(),
            reddit_res.hide_selectors.len(),
            reddit_res.injected_script.len()
        );

        // 3. Google Ads / Analytics should return surrogate redirects.
        let ga_req = Request::new(
            "https://www.google-analytics.com/analytics.js",
            "https://www.nytimes.com/",
            "script",
            "get",
        )
        .unwrap();
        let ga_res = engine.check_network_request(&ga_req);
        assert!(ga_res.should_block(), "expected analytics.js blocked");
        println!(
            "analytics.js: should_block={}, redirect={}",
            ga_res.should_block(),
            ga_res
                .redirect
                .as_deref()
                .map(|s| &s[..s.len().min(60)])
                .unwrap_or("<none>")
        );

        let ads_req = Request::new(
            "https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js",
            "https://www.forbes.com/",
            "script",
            "get",
        )
        .unwrap();
        let ads_res = engine.check_network_request(&ads_req);
        assert!(ads_res.should_block(), "expected adsbygoogle.js blocked");
        println!(
            "adsbygoogle.js: should_block={}, redirect={}",
            ads_res.should_block(),
            ads_res
                .redirect
                .as_deref()
                .map(|s| &s[..s.len().min(60)])
                .unwrap_or("<none>")
        );
        assert!(
            ads_res.redirect.is_some() || ga_res.redirect.is_some(),
            "expected at least one surrogate redirect data URL"
        );

        // 4. $removeparam tracking stripping via AdGuard URL Tracking.
        let param_req = Request::new(
            "https://www.youtube.com/watch?v=abc123&si=trackme123",
            "https://www.youtube.com/",
            "document",
            "get",
        )
        .unwrap();
        let param_res = engine.check_network_request(&param_req);
        println!(
            "removeparam YouTube ?si=: rewritten_url={:?}",
            param_res.rewritten_url
        );
    }
}
