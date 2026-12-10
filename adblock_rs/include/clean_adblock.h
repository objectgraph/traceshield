#ifndef CLEAN_ADBLOCK_H_
#define CLEAN_ADBLOCK_H_

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct CleanAdblockEngine CleanAdblockEngine;

typedef struct CleanNetworkResult {
  bool should_block;
  bool important;
  // Heap-allocated UTF-8 strings (NULL if absent). Free with
  // clean_adblock_free_network_result().
  // |redirect| is a data:<mime>;base64,... URI for `$redirect=` / `$redirect-rule=`
  // surrogates when a blocking rule matched.
  char* redirect;
  // |rewritten_url| is the stripped URL for `$removeparam=` rules.
  char* rewritten_url;
} CleanNetworkResult;

typedef struct CleanCosmeticResources {
  // Domain-specific CSS stylesheet (validated hide selectors + pure-CSS
  // :style() rules, one rule per line), or NULL if none apply.
  char* hide_css;
  // Scriptlet JS (wrapped with `scriptletGlobals` prelude) to execute in the
  // page's MAIN world at document_start, or NULL if none apply.
  char* injected_script;
  // JSON array of procedural cosmetic filter objects (`:has-text`, `:upward`,
  // `:remove`, etc.) to evaluate dynamically with a MutationObserver, or NULL.
  char* procedural_json;
  // True when a `$generichide` exception applies to this URL.
  bool generichide;
} CleanCosmeticResources;

// Builds an adblock-rust Engine from UTF-8 filter list text (EasyList,
// EasyPrivacy, AdGuard, uBlock Origin syntax).
CleanAdblockEngine* clean_adblock_create_from_rules(const char* rules_utf8,
                                                    size_t len,
                                                    uint64_t* out_rule_count);

// Loads a precompiled FlatBuffer .dat snapshot created by `compile_filters`.
CleanAdblockEngine* clean_adblock_create_from_dat(const uint8_t* data,
                                                  size_t len);

// Loads scriptlet & surrogate redirect resources from a JSON array of
// adblock::resources::Resource objects (e.g. `resources.json`).
// Must be called during initialization before concurrent queries begin.
// Returns the number of resources loaded, or 0 on error.
uint64_t clean_adblock_load_resources_json(CleanAdblockEngine* engine,
                                           const uint8_t* json_utf8,
                                           size_t len);

// Destroys an engine.
void clean_adblock_destroy(CleanAdblockEngine* engine);

// Evaluates a network request against loaded rules. Thread-safe.
CleanNetworkResult clean_adblock_check_network(const CleanAdblockEngine* engine,
                                               const char* url,
                                               const char* source_url,
                                               const char* request_type,
                                               const char* method);

// Frees strings inside CleanNetworkResult.
void clean_adblock_free_network_result(CleanNetworkResult result);

// Returns comma-separated Content-Security-Policy directives to inject on
// document or sub_frame responses (`$csp=` rules), or NULL if none apply.
// Free with clean_adblock_free_string().
char* clean_adblock_get_csp_directives(const CleanAdblockEngine* engine,
                                       const char* url,
                                       const char* source_url,
                                       const char* request_type,
                                       const char* method);

// Returns domain-specific cosmetic CSS + document_start scriptlet JS for |url|.
// Free with clean_adblock_free_cosmetic_resources().
CleanCosmeticResources clean_adblock_cosmetic_resources(
    const CleanAdblockEngine* engine,
    const char* url);

// Frees strings inside CleanCosmeticResources.
void clean_adblock_free_cosmetic_resources(CleanCosmeticResources resources);

// Legacy helper: returns only the CSS stylesheet for |url|, or NULL if none.
// Free with clean_adblock_free_string().
char* clean_adblock_cosmetic_css(const CleanAdblockEngine* engine,
                                 const char* url);

// Frees a string returned by clean_adblock_cosmetic_css() or
// clean_adblock_get_csp_directives().
void clean_adblock_free_string(char* ptr);

#ifdef __cplusplus
}  // extern "C"
#endif

#endif  // CLEAN_ADBLOCK_H_
