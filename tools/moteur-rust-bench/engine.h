// Banc de latence Rust + C++ — l'interface C commune aux DEUX moteurs (engine-rs/ et engine_cpp.cpp).
// Le moteur possède le graphe et ses fils ; il ne connaît ni JUCE ni la façon dont un plugin tourne.
#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct OESlot {              // un objet, vu d'un hôte de plugins (mémoire partagée)
    uint32_t* sreq;                  // mode « chain » : requête et réponse propres au slot
    uint32_t* sdone;
    float* in[2];
    float* out[2];
} OESlot;

typedef struct OEHost {              // un processus d'hôte (mémoire partagée)
    uint32_t* req;                   // mode « batch » : une requête pour tous les slots
    uint32_t* done;
    uint64_t* ticket;                // (époque << 32) | prochain slot
    int32_t*  remaining;
    int32_t*  dead;                  // posé par le banc quand le processus est mort
    int32_t   num_slots;
    const OESlot* slots;
} OEHost;

enum { OE_INPROC = 0, OE_CHAIN = 1, OE_BATCH = 2, OE_HYBRID = 3 };

typedef struct OEConfig {
    int32_t objects, stems, block, workers, spin, mode;
    int32_t live;                    // hybrid : les `live` premiers objets restent dans le processus
    int32_t wait_kind;               // 0 = os_sync_wait_on_address (14.4+), 1 = __ulock (privé)
    const float* source;             // mono, lu en boucle, chaque objet à son décalage
    int64_t source_len;
    int32_t num_hosts;
    const OEHost* hosts;             // objet sandboxé k (compté depuis le premier) -> hôte k % G, slot k / G
    void* ctx;
    void (*process_chain)(void* ctx, int32_t object, float* const* ch, int32_t n);
    void (*thread_start)(void* ctx, int32_t worker);
    void (*thread_stop)(void* ctx, int32_t worker);
} OEConfig;

// L'objet 0 lit l'ENTRÉE (il est « live ») ; les autres lisent `source`.
// Rend le nombre d'objets muets sur ce bloc parce que leur hôte n'a pas répondu à temps.
#define OE_DECL(p) \
    void*   p##_create (const OEConfig*); \
    int32_t p##_process (void*, int64_t pos, const float* in, float* outL, float* outR, uint64_t deadline); \
    void    p##_destroy (void*); \
    double  p##_ffi_ns (void (*cb)(void*, int32_t, float* const*, int32_t), void* ctx, int64_t iters);
OE_DECL (oers)
OE_DECL (oecpp)
#ifdef __cplusplus
}
#endif
