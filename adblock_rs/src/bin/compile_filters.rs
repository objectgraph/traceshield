use std::env;
use std::fs;
use std::process;
use std::time::Instant;

use adblock::lists::{FilterSet, ParseOptions};
use adblock::Engine;

fn main() {
    let args: Vec<String> = env::args().collect();
    if args.len() != 3 {
        eprintln!("Usage: {} <input-filters.txt> <output-filters.dat>", args[0]);
        process::exit(2);
    }

    let t0 = Instant::now();
    let text = fs::read_to_string(&args[1]).unwrap_or_else(|e| {
        eprintln!("Failed to read {}: {}", args[1], e);
        process::exit(1);
    });

    let mut rule_count: u64 = 0;
    for line in text.lines() {
        let trimmed = line.trim();
        if !trimmed.is_empty() && !trimmed.starts_with('!') && !trimmed.starts_with('[') {
            rule_count += 1;
        }
    }

    let mut filter_set = FilterSet::new(false);
    filter_set.add_filter_list(text, ParseOptions::default());
    let engine = Engine::new_with_filter_set(filter_set);
    let bytes = engine.serialize();

    fs::write(&args[2], &bytes).unwrap_or_else(|e| {
        eprintln!("Failed to write {}: {}", args[2], e);
        process::exit(1);
    });

    // Write rule count metadata sidecar so UI can display exact loaded rule count.
    let meta_path = format!("{}.meta", args[2]);
    let _ = fs::write(&meta_path, format!("{}\n", rule_count));

    println!(
        "Compiled {} rules -> {} ({:.2} MB) in {:.2}s",
        rule_count,
        args[2],
        bytes.len() as f64 / (1024.0 * 1024.0),
        t0.elapsed().as_secs_f64()
    );
}
