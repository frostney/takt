/* takt — embeddable FreePascal decision engine C ABI (dynamic library).
 *
 * All JSON inputs and outputs are NUL-terminated UTF-8 strings.
 * Strings returned by takt_model_info_json, takt_engine_decide_json, and
 * takt_engine_decide_batch_json are heap-allocated by takt and MUST be freed
 * with takt_free_string().
 *
 * Strings returned by takt_version() and takt_last_error() are borrowed and
 * MUST NOT be passed to takt_free_string().
 *
 * Thread safety, errors, & lifetime:
 * - One takt_model_t may be shared across threads to create independent
 *   takt_engine_t handles.
 * - Each takt_engine_t serializes its own execution internally.
 * - Callers MUST NOT free a handle while another thread is using it, and MUST
 *   NOT use a handle after freeing it (undefined behavior; internal handle
 *   checks are best-effort only).
 * - takt_last_error() is thread-local. takt_version(), takt_last_error(), and
 *   takt_free_string() preserve the current error string; all other takt_*
 *   functions clear takt_last_error() on entry and populate it on error
 *   (including NULL returns, invalid non-NULL handles, and non-NULL JSON
 *   responses containing {"ok":false,...}).
 */

#ifndef TAKT_H
#define TAKT_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct takt_model takt_model_t;
typedef struct takt_engine takt_engine_t;

typedef enum takt_backend {
  TAKT_BACKEND_AUTO = 0,
  TAKT_BACKEND_METAL = 1,
  TAKT_BACKEND_CPU = 2
} takt_backend_t;

/* Returns the library semantic version (borrowed, do not free; does not modify
 * takt_last_error()). */
const char *takt_version(void);

/* Returns the last error message on the calling thread, or "" if none
 * (borrowed, do not free; does not modify takt_last_error()). */
const char *takt_last_error(void);

/* Frees a heap-allocated UTF-8 string returned by takt_*_json (NULL-safe; does
 * not modify takt_last_error()). */
void takt_free_string(char *text);

/* Loads a Laya GGUF model from disk.
 * backend must be one of takt_backend_t (0=auto, 1=metal, 2=cpu).
 * expected_sha256 may be NULL or "" to skip digest verification.
 * Returns NULL on error (inspect takt_last_error()). */
takt_model_t *takt_model_load_file(const char *path,
                                   int32_t backend,
                                   const char *expected_sha256);

/* Creates the deterministic CPU reference model (zero weights on disk).
 * Returns NULL on error. */
takt_model_t *takt_model_load_reference(void);

/* Returns model metadata as a newly allocated JSON string, or NULL on error. */
char *takt_model_info_json(takt_model_t *model);

/* Returns 1 if model is currently loaded, or 0 if unloaded, NULL, or invalid
 * (sets takt_last_error() when model is NULL or invalid). */
int32_t takt_model_is_loaded(takt_model_t *model);

/* Releases resident weights while keeping the handle valid (NULL is a no-op;
 * invalid non-NULL handles set takt_last_error()). */
void takt_model_unload(takt_model_t *model);

/* Frees a model handle (NULL is a no-op; invalid non-NULL handles set
 * takt_last_error()). Existing engines keep an internal reference to the model
 * and remain memory-safe. */
void takt_model_free(takt_model_t *model);

/* Creates a lightweight execution engine bound to model.
 * Returns NULL on error (e.g. NULL, invalid, or unloaded model). */
takt_engine_t *takt_engine_create(takt_model_t *model);

/* Runs Decide on a UTF-8 JSON request {"state": ..., "questions": ...}.
 * Returns a newly allocated JSON response string, or NULL on invalid handle,
 * NULL request, JSON parse error, or internal error.
 * A non-NULL response with {"ok":false} also sets takt_last_error(). */
char *takt_engine_decide_json(takt_engine_t *engine, const char *request_json);

/* Runs DecideBatch on a UTF-8 JSON request {"items": [...]}.
 * Returns a newly allocated JSON response string, or NULL on invalid handle,
 * NULL request, JSON parse error, or internal error.
 * A non-NULL response with {"ok":false} also sets takt_last_error(). */
char *takt_engine_decide_batch_json(takt_engine_t *engine,
                                    const char *request_json);

/* Frees an engine handle (NULL is a no-op; invalid non-NULL handles set
 * takt_last_error()). */
void takt_engine_free(takt_engine_t *engine);

#ifdef __cplusplus
}
#endif

#endif /* TAKT_H */
