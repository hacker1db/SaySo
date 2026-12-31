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

/* AudioPrep */
typedef struct SaysoHighPass {
    float r;
    float x1;
    float y1;
} SaysoHighPass;

typedef struct SaysoAudioOptions {
    bool enabled;
    bool trim_silence;
    bool normalize;
} SaysoAudioOptions;

int32_t sayso_audio_high_pass_process(SaysoHighPass *state, float *samples, size_t len);
int32_t sayso_audio_frame_energies(const float *samples, size_t len, float *out, size_t out_cap, size_t *out_len);
int32_t sayso_audio_speech_threshold(const float *energies, size_t len, bool *out_has, float *out_threshold);
int32_t sayso_audio_speech_mask(const float *energies, size_t len, size_t hangover, uint8_t *out_mask);
int32_t sayso_audio_has_speech(const float *energies, size_t len, bool *out);
int32_t sayso_audio_trim_range(const float *energies, size_t len, size_t sample_count,
                               bool *out_has, size_t *out_lower, size_t *out_upper);
int32_t sayso_audio_compact(const float *samples, size_t samples_len,
                            const uint8_t *mask, size_t mask_len,
                            float *out, size_t out_cap, size_t *out_len);
int32_t sayso_audio_plan_cut(const float *energies, size_t len,
                             double min_seconds, double max_seconds,
                             bool *out_has, size_t *out_cut);
int32_t sayso_audio_ends_in_pause(const float *energies, size_t len, size_t frames, bool *out);
int32_t sayso_audio_normalization_gain(const float *samples, size_t samples_len,
                                       const float *energies, size_t energies_len,
                                       float *out_gain);
int32_t sayso_audio_normalize_in_place(float *samples, size_t len);
int32_t sayso_audio_prepare(const float *samples, size_t samples_len,
                            bool has_energies, const float *energies, size_t energies_len,
                            SaysoAudioOptions options,
                            float *out, size_t out_cap,
                            bool *out_has_speech, size_t *out_len);
int32_t sayso_audio_rms(const float *samples, size_t len, float *out);
int32_t sayso_audio_peak_level(const float *samples, size_t len, float *out);

/* ClarifyGuard */
int32_t sayso_clarify_pieces(const uint8_t *text_ptr, size_t text_len,
                             size_t min_words, size_t max_words, SaysoStrList *out);
int32_t sayso_clarify_split_sentences(const uint8_t *text_ptr, size_t text_len, SaysoStrList *out);
int32_t sayso_clarify_words(const uint8_t *text_ptr, size_t text_len, SaysoStrList *out);
int32_t sayso_clarify_tokens(const uint8_t *text_ptr, size_t text_len, SaysoStrList *out);
int32_t sayso_clarify_similarity(const uint8_t *a_ptr, size_t a_len,
                                 const uint8_t *b_ptr, size_t b_len, double *out);
int32_t sayso_clarify_kept(const SaysoStrView *input_ptr, size_t input_len,
                           const SaysoStrView *output_ptr, size_t output_len,
                           uint8_t *out_flags);
int32_t sayso_clarify_digits(const uint8_t *text_ptr, size_t text_len, SaysoStrList *out);
int32_t sayso_clarify_names(const uint8_t *text_ptr, size_t text_len, SaysoStrList *out);
int32_t sayso_clarify_clean(const uint8_t *reply_ptr, size_t reply_len, SaysoBuf *out);
int32_t sayso_clarify_verdict(const uint8_t *reply_ptr, size_t reply_len,
                              const uint8_t *input_ptr, size_t input_len,
                              bool *out_accepted, SaysoBuf *out_text, SaysoBuf *out_reason);

/* Shortcut / TapGesture */
typedef enum SaysoGestureOutput {
    SAYSO_GESTURE_NONE = 0,
    SAYSO_GESTURE_START = 1,
    SAYSO_GESTURE_STOP = 2,
    SAYSO_GESTURE_CANCEL = 3,
} SaysoGestureOutput;

typedef struct SaysoTapGesture {
    double max_tap;
    double max_gap;
    double hold_delay;
    double down_at;
    double last_tap_up;
    uint16_t down_key_code;
    bool hold_active;
    bool has_down_at;
    bool has_down_key_code;
    bool spoiled;
    bool has_last_tap_up;
    bool started_on_down;
} SaysoTapGesture;

int32_t sayso_shortcut_device_mask(uint16_t key_code, bool *out_has, size_t *out_mask);
int32_t sayso_shortcut_device_pair_mask(uint16_t key_code, bool *out_has, size_t *out_mask);
bool sayso_shortcut_is_key_down(uint16_t key_code, size_t raw_flags, bool generic_flag_present);
SaysoTapGesture sayso_gesture_new(void);
bool sayso_gesture_is_pressed(const SaysoTapGesture *gesture);
uint8_t sayso_gesture_trigger_down(SaysoTapGesture *gesture, double t, bool has_key_code, uint16_t key_code, bool active);
uint8_t sayso_gesture_trigger_up(SaysoTapGesture *gesture, double t, bool active);
uint8_t sayso_gesture_other_input(SaysoTapGesture *gesture);
uint8_t sayso_gesture_hold_check(SaysoTapGesture *gesture, double t, bool active);
void sayso_gesture_reset(SaysoTapGesture *gesture);

/* Statistics */
double sayso_stats_saved_seconds(int64_t words, double seconds);

/* Draft */
int32_t sayso_draft_save(const uint8_t *folder_ptr, size_t folder_len,
                         const uint8_t *text_ptr, size_t text_len);
int32_t sayso_draft_clear(const uint8_t *folder_ptr, size_t folder_len);
int32_t sayso_draft_keep_interrupted(const uint8_t *folder_ptr, size_t folder_len);
int32_t sayso_draft_recoverable(const uint8_t *folder_ptr, size_t folder_len,
                                bool *out_has, SaysoBuf *out_text);
int32_t sayso_draft_clear_recoverable(const uint8_t *folder_ptr, size_t folder_len);

/* FoundryConfig */
typedef enum SaysoFoundryProto {
    SAYSO_FOUNDRY_MAI_REALTIME = 0,
    SAYSO_FOUNDRY_SPEECH_FAST = 1,
    SAYSO_FOUNDRY_OPENAI_AUDIO = 2,
} SaysoFoundryProto;

int32_t sayso_foundry_is_streaming_model(const uint8_t *model_ptr, size_t model_len, bool *out);
int32_t sayso_foundry_protocol_for_deployment(const uint8_t *model_ptr, size_t model_len, uint8_t *out_proto);
int32_t sayso_foundry_deployment_name(const uint8_t *input_ptr, size_t input_len,
                                      bool *out_has, SaysoBuf *out_name);
int32_t sayso_foundry_has_non_empty_subdomain(const uint8_t *host_ptr, size_t host_len,
                                              const uint8_t *suffix_ptr, size_t suffix_len, bool *out);
int32_t sayso_foundry_is_allowed_azure_url(const uint8_t *scheme_ptr, size_t scheme_len,
                                           const uint8_t *host_ptr, size_t host_len,
                                           const uint8_t *path_ptr, size_t path_len, bool *out);
int32_t sayso_foundry_is_stt_deployment(const uint8_t *model_ptr, size_t model_len,
                                        const SaysoStrView *cap_kv_ptr, size_t cap_kv_len, bool *out);
int32_t sayso_foundry_resource_name(const uint8_t *input_ptr, size_t input_len,
                                    bool *out_has, SaysoBuf *out_name);
int32_t sayso_foundry_pcm16(const float *samples, size_t len, SaysoBuf *out);
int32_t sayso_foundry_wav(const float *samples, size_t len, uint32_t sample_rate, SaysoBuf *out);
int32_t sayso_foundry_multipart(const uint8_t *wav_ptr, size_t wav_len,
                                const uint8_t *def_ptr, size_t def_len,
                                const uint8_t *boundary_ptr, size_t boundary_len,
                                SaysoBuf *out);
int32_t sayso_foundry_openai_multipart(const uint8_t *wav_ptr, size_t wav_len,
                                       bool has_lang, const uint8_t *lang_ptr, size_t lang_len,
                                       const uint8_t *boundary_ptr, size_t boundary_len,
                                       SaysoBuf *out);
int32_t sayso_foundry_definition(const uint8_t *model_ptr, size_t model_len, SaysoBuf *out);
int32_t sayso_foundry_realtime_session_update(const uint8_t *model_ptr, size_t model_len,
                                              bool has_lang, const uint8_t *lang_ptr, size_t lang_len,
                                              SaysoBuf *out);
int32_t sayso_foundry_realtime_audio_append(const float *samples, size_t len, SaysoBuf *out);
int32_t sayso_foundry_parse_deployments(const uint8_t *data_ptr, size_t data_len,
                                        SaysoStrList *out_deployments,
                                        bool *out_has_next, SaysoBuf *out_next_link);
int32_t sayso_foundry_parse_realtime_event(const uint8_t *data_ptr, size_t data_len,
                                           uint8_t *out_kind, SaysoBuf *out_payload);
int32_t sayso_foundry_transcript_from_response(const uint8_t *data_ptr, size_t data_len,
                                               bool *out_has, SaysoBuf *out_text);
int32_t sayso_foundry_openai_transcript_from_response(const uint8_t *data_ptr, size_t data_len,
                                                      bool *out_has, SaysoBuf *out_text);
int32_t sayso_foundry_error_reason(int32_t status, const uint8_t *body_ptr, size_t body_len,
                                   uint8_t proto, SaysoBuf *out);

#ifdef __cplusplus
}
#endif

#endif /* SAYSO_CORE_H */
