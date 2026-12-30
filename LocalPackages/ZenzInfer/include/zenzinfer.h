#ifndef ZENZINFER_H
#define ZENZINFER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct zenz_engine zenz_engine;

typedef bool (*zenz_abort_callback)(void *user_data);

typedef struct {
    const char *before;     /* Left context (U+EE02). May be NULL. */
    const char *after;      /* Right context (U+EE07). May be NULL. */
    const char *profile;    /* Profile text (U+EE03). May be NULL. */
    const char *topic;      /* Topic text (U+EE04). May be NULL. */
    const char *style;      /* Style text (U+EE05). May be NULL. */
    const char *preference; /* Preference text (U+EE06). May be NULL. */
} zenz_context_t;

typedef struct {
    float log_probability;  /* Includes EOS. Higher is better. */
    int32_t matched_tokens; /* Greedy prefix length, excluding EOS. */
    int32_t next_token;     /* First disagreement or prediction after the candidate. */
} zenz_score_t;

/*
 * Use each engine serially. Strings are NUL-terminated UTF-8.
 * Functions returning `const char *` return NULL on success or a static error
 * name on failure. Never free the returned error string.
 */
const char *zenz_open(const char *path, size_t threads, size_t context, zenz_engine **out);
void zenz_close(zenz_engine *engine);
void zenz_reset(zenz_engine *engine);

/*
 * Registers an abort callback polled during inference. Returning true aborts
 * the current call with "Cancelled". Pass NULL to clear.
 */
void zenz_set_abort_callback(zenz_engine *engine, zenz_abort_callback callback, void *user_data);

/* Returns vocabulary size or context size (0 if `engine` is NULL). */
size_t zenz_vocab_size(const zenz_engine *engine);
size_t zenz_context_size(const zenz_engine *engine);

/* `ctx` may be NULL. `*out` is borrowed until the next conversion or close. */
const char *zenz_convert(
    zenz_engine *engine,
    const char *reading,
    const zenz_context_t *ctx,
    size_t max_tokens,
    const char **out
);

/*
 * Same as `zenz_convert`, also returning cumulative log probability (including EOS).
 * `ctx` and `out_log_probability` may be NULL. `*out_text` is borrowed until the next
 * conversion or close.
 */
const char *zenz_convert_with_score(
    zenz_engine *engine,
    const char *reading,
    const zenz_context_t *ctx,
    size_t max_tokens,
    const char **out_text,
    float *out_log_probability
);

/* Supply `count` output slots matching `candidates`. `ctx` may be NULL. */
const char *zenz_score(
    zenz_engine *engine,
    const char *reading,
    const zenz_context_t *ctx,
    const char *const *candidates,
    size_t count,
    zenz_score_t *out
);

/* Low-level tokenizer and logit evaluation APIs. */
const char *zenz_tokenize(
    const zenz_engine *engine,
    const char *text,
    uint16_t *out_tokens,
    size_t max_tokens,
    size_t *out_count
);

/* Returns raw bytes of a vocabulary piece (may be partial UTF-8). Borrowed until close. */
const char *zenz_piece(
    const zenz_engine *engine,
    uint16_t token,
    const char **out_bytes,
    size_t *out_len
);

/* Evaluates `tokens[0..count]` and returns borrowed logits of length `*out_vocab_size`. */
const char *zenz_evaluate(
    zenz_engine *engine,
    const uint16_t *tokens,
    size_t count,
    const float **out_logits,
    size_t *out_vocab_size
);

/*
 * HaniWord addition: copies the logits of every position in `[first, count)` into `out_logits`,
 * one row of vocabulary size per token (`out_len` is the capacity in floats).
 * `parents` may be NULL (a plain sequence). Otherwise `parents[i]` is the index of the parent of token i, plus 1;
 * tokens up to and including `first` must be a plain sequence (`parents[i] == i`), and a parent must come before its children.
 */
const char *zenz_evaluate_rows(
    zenz_engine *engine,
    const uint16_t *tokens,
    size_t count,
    size_t first,
    const size_t *parents,
    float *out_logits,
    size_t out_len
);

#ifdef __cplusplus
}
#endif

#endif
