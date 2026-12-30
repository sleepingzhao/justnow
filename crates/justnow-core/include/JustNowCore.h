#ifndef JUSTNOW_CORE_H
#define JUSTNOW_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// One mutable scan per worker. The handle must not be shared between threads.
// No arguments are retained. Input strings are UTF-8, NUL terminated.
typedef struct JNRecent JNRecent;
JNRecent *jn_recent_new(void);
void jn_recent_free(JNRecent *scan);
int32_t jn_recent_add(JNRecent *scan, const char *directory, const char *label);
size_t jn_recent_count(const JNRecent *scan);

// Returned strings are independent Rust allocations, or NULL on failure.
// Copy each string into Swift and release it exactly once with jn_string_free.
char *jn_recent_path(const JNRecent *scan, size_t index);
char *jn_recent_label(const JNRecent *scan, size_t index);
char *jn_recent_age(const JNRecent *scan, size_t index);
void jn_string_free(char *value);

uint64_t jn_max_pixels(void);
// 8-bit RGBA, tightly packed top-to-bottom, premultiplied alpha.
char *jn_save_premultiplied_rgba(uint32_t width, uint32_t height,
                                 const uint8_t *bytes, size_t length);
void jn_cleanup(void);

#ifdef __cplusplus
}
#endif
#endif
