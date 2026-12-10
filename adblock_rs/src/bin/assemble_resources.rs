use std::collections::HashSet;
use std::env;
use std::fs;
use std::path::Path;
use std::process;

use adblock::resources::resource_assembler::assemble_web_accessible_resources;
use adblock::resources::{InMemoryResourceStorage, Resource};

fn main() {
    let args: Vec<String> = env::args().collect();
    if args.len() != 6 {
        eprintln!(
            "Usage: {} <ublock_war_dir> <ublock_redirect_resources.js> <ublock_scriptlets.json> <brave_resources.json> <out_resources.json>",
            args[0]
        );
        process::exit(2);
    }

    let war_dir = Path::new(&args[1]);
    let redirect_js = Path::new(&args[2]);
    let scriptlets_json = Path::new(&args[3]);
    let brave_json = Path::new(&args[4]);
    let out_path = Path::new(&args[5]);

    let mut combined: Vec<Resource> = Vec::new();
    let mut seen_idents: HashSet<String> = HashSet::new();

    let mut push_unique = |mut res: Resource| {
        if seen_idents.contains(&res.name) {
            return;
        }
        seen_idents.insert(res.name.clone());
        res.aliases.retain(|a| {
            if seen_idents.contains(a) {
                false
            } else {
                seen_idents.insert(a.clone());
                true
            }
        });
        combined.push(res);
    };

    // 1. uBlock Origin redirect surrogates (noopjs, adsbygoogle, analytics, 2x2.png, etc.)
    let war_resources = assemble_web_accessible_resources(war_dir, redirect_js);
    let war_count = war_resources.len();
    for res in war_resources {
        if res.name == "google-ima-dai.js" {
            continue;
        }
        push_unique(res);
    }

    // 2. uBlock Origin builtin scriptlets (set-constant, json-prune, abort-on-property-read, etc.)
    let scriptlets_bytes = fs::read(scriptlets_json).unwrap_or_else(|e| {
        eprintln!("Failed to read {}: {}", scriptlets_json.display(), e);
        process::exit(1);
    });
    let ubo_scriptlets: Vec<Resource> =
        serde_json::from_slice(&scriptlets_bytes).unwrap_or_else(|e| {
            eprintln!("Failed to parse {}: {}", scriptlets_json.display(), e);
            process::exit(1);
        });
    let scriptlet_count = ubo_scriptlets.len();
    for res in ubo_scriptlets {
        push_unique(res);
    }

    // 3. Brave custom scriptlets (YouTube/consent/de-amp fixes)
    if brave_json.exists() {
        let brave_bytes = fs::read(brave_json).unwrap_or_else(|e| {
            eprintln!("Failed to read {}: {}", brave_json.display(), e);
            process::exit(1);
        });
        let brave_resources: Vec<Resource> =
            serde_json::from_slice(&brave_bytes).unwrap_or_else(|e| {
                eprintln!("Failed to parse {}: {}", brave_json.display(), e);
                process::exit(1);
            });
        for res in brave_resources {
            push_unique(res);
        }
    }

    // Validate every resource loads cleanly into adblock-rust's InMemoryResourceStorage.
    let mut storage = InMemoryResourceStorage::default();
    let mut valid_resources: Vec<Resource> = Vec::with_capacity(combined.len());
    let mut skipped = 0usize;
    for res in combined {
        match storage.add_resource(res.clone()) {
            Ok(()) => valid_resources.push(res),
            Err(e) => {
                eprintln!("Skipping resource '{}': {:?}", res.name, e);
                skipped += 1;
            }
        }
    }

    let out_json = serde_json::to_vec(&valid_resources).unwrap_or_else(|e| {
        eprintln!("Failed to serialize resources JSON: {}", e);
        process::exit(1);
    });
    fs::write(out_path, &out_json).unwrap_or_else(|e| {
        eprintln!("Failed to write {}: {}", out_path.display(), e);
        process::exit(1);
    });

    println!(
        "Assembled {} resources (uBO redirects={}, uBO scriptlets={}, skipped={}) -> {} ({:.2} MB)",
        valid_resources.len(),
        war_count,
        scriptlet_count,
        skipped,
        out_path.display(),
        out_json.len() as f64 / (1024.0 * 1024.0)
    );
}
