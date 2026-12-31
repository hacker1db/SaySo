#ifndef SAYSO_CORE_H
#define SAYSO_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum SaysoStatus {
    SAYSO_OK = 0,
    SAYSO_ERR_NULL = 1,
    SAYSO_ERR_INVALID_UTF8 = 2,
    SAYSO_ERR_INVALID_ARG = 3,
    SAYSO_ERR_IO = 4,
    SAYSO_ERR_PANIC = -1,
} SaysoStatus;

/* Owned UTF-8 / byte buffer allocated by Rust. Release with sayso_buf_free(). */
typedef struct SaysoBuf {
    uint8_t *ptr;
    size_t len;
    size_t cap;
} SaysoBuf;

/* Owned float buffer allocated by Rust. Release with sayso_f32_buf_free(). */
typedef struct SaysoF32Buf {
    float *ptr;
    size_t len;
    size_t cap;
} SaysoF32Buf;

/* Owned list of UTF-8 buffers allocated by Rust. Release with sayso_str_list_free(). */
typedef struct SaysoStrList {
    SaysoBuf *items;
    size_t len;
    size_t cap;
} SaysoStrList;

/* Borrowed UTF-8 slice passed from Swift/C into Rust. */
typedef struct SaysoStrView {
    const uint8_t *ptr;
    size_t len;
} SaysoStrView;

uint32_t sayso_abi_version(void);
void sayso_buf_free(SaysoBuf buf);
void sayso_f32_buf_free(SaysoF32Buf buf);
void sayso_str_list_free(SaysoStrList list);

/* TextCleanup */
int32_t sayso_text_tidy(const uint8_t *ptr, size_t len, SaysoBuf *out);
int32_t sayso_text_corrections(const uint8_t *ptr, size_t len, SaysoBuf *out);
int32_t sayso_text_capitalize_sentences(const uint8_t *ptr, size_t len, SaysoBuf *out);
int32_t sayso_text_apply_custom_words(const uint8_t *text_ptr, size_t text_len,
                                      const uint8_t *rules_ptr, size_t rules_len,
                                      SaysoBuf *out);
/* Returns flattened [from0, to0, from1, to1, ...] list. */
int32_t sayso_text_custom_rules(const uint8_t *rules_ptr, size_t rules_len, SaysoStrList *out);
int32_t sayso_text_custom_words_idempotent(const uint8_t *rules_ptr, size_t rules_len, bool *out);
int32_t sayso_text_join(const SaysoStrView *parts_ptr, size_t parts_len, SaysoBuf *out);

#ifdef __cplusplus
}
#endif

#endif /* SAYSO_CORE_H */
