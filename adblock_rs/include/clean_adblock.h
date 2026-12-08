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
  char* redirect;
  char* rewritten_url;
} CleanNetworkResult;

// Builds an adblock-rust Engine from UTF-8 filter list text (EasyList,
// EasyPrivacy, AdGuard, uBlock Origin syntax).
CleanAdblockEngine* clean_adblock_create_from_rules(const char* rules_utf8,
                                                    size_t len,
                                                    uint64_t* out_rule_count);

// Loads a precompiled FlatBuffer .dat snapshot created by `compile_filters`.
CleanAdblockEngine* clean_adblock_create_from_dat(const uint8_t* data,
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

// Returns a CSS stylesheet hiding domain-specific cosmetic ad selectors for
// |url|, or NULL if none apply. Free with clean_adblock_free_string().
char* clean_adblock_cosmetic_css(const CleanAdblockEngine* engine,
                                 const char* url);

// Frees a string returned by clean_adblock_cosmetic_css().
void clean_adblock_free_string(char* ptr);

#ifdef __cplusplus
}  // extern "C"
#endif

#endif  // CLEAN_ADBLOCK_H_
