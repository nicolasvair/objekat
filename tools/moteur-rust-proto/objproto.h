// Prototype du moteur Rust — l'interface C entre le graphe (engine/, Rust) et ce qui touche à JUCE (host.cpp).
// Le moteur ne connaît ni JUCE, ni les fichiers : il reçoit des échantillons, un graphe, et une fonction
// « traite le plugin n ». Tous les temps sont en secondes, ceux de la timeline du projet (enfants de groupe compris).
#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

enum { OP_CLIP = 0, OP_GROUP = 1, OP_AUX = 2, OP_STEM = 3, OP_MASTER = 4, OP_FEED = 5, OP_INPUT = 6 };
enum { OP_FX_PLUGIN = 0, OP_FX_COMPRESSOR = 1 };
enum { OP_TAP_INPUT = 0, OP_TAP_PRE = 1, OP_TAP_POST = 2 };

typedef struct OPSource { const float* ch[2]; int64_t frames; double sr; } OPSource;   // ch[1] nul = mono

typedef struct OPFx {
    int32_t kind, id;            // id : passé à `process`
    int32_t latency;             // échantillons, celle que le plugin annonce
    int32_t host, slot;          // host >= 0 : la chaîne tourne dans l'hôte, un bloc en avance
    float   p[4];                // compresseur : seuil, ratio, attaque ms, relâche ms
} OPFx;

typedef struct OPNode {
    int32_t kind, parent;        // parent : indice du groupe, du stem ou du master
    double  start, duration;
    int32_t source, muted;
    double  offset, speed;       // offset : secondes de SOURCE
    double  loop_in, loop_out;   // secondes de source, vides = pas de boucle
    double  fade_in, fade_out;
    int32_t curve_in, curve_out;
    float   bend_in, bend_out, gain_db, pan;
    const OPFx* fx; int32_t num_fx, pad;
} OPNode;

typedef struct OPSend { int32_t from, to, tap; float level_db; } OPSend;

typedef struct OPSlot { uint32_t* sreq; uint32_t* sdone; float* in[2]; float* out[2]; } OPSlot;
typedef struct OPHost { uint32_t* req; int32_t* dead; const OPSlot* slots; int32_t num_slots, pad; } OPHost;

typedef struct OPConfig {
    double  sr;
    int32_t block, workers, spin, offline;
    int32_t compat;            // reproduit deux particularités de Tracktion (voir README), pour la comparaison
    const OPNode* nodes; const OPSend* sends; const OPSource* sources; const OPHost* hosts;
    int32_t num_nodes, num_sends, num_sources, num_hosts;
    const float* sinc; int32_t sinc_len, sinc_inc;     // table de libsamplerate (sincMedium ou sincBest)
    void* ctx;
    void (*process) (void* ctx, int32_t id, float* const* ch, int32_t n);
    void (*thread_start) (void* ctx, int32_t worker);
    void (*thread_stop) (void* ctx, int32_t worker);
} OPConfig;

void*   op_create  (const OPConfig*);
int32_t op_preroll (void*);                            // blocs à jouer avant le départ pour amorcer les latences
int32_t op_process (void*, int64_t pos, float* l, float* r, uint64_t deadline);  // rend le nombre de chaînes en retard ou mortes
void    op_set_gain (void*, int32_t node, float db, float pan);                  // depuis n'importe quel fil
int32_t op_node_silent (void*, int32_t node);          // diagnostic : le nœud s'est-il tu faute d'hôte au dernier bloc ?
void    op_destroy (void*);
// Deux tailles de bloc : un moteur au gros bloc écrit des anneaux en avance, un moteur au petit bloc les lit (OP_FEED).
void*    op_ring_create (int32_t len);
uint32_t op_ring_missed (const void*);
void     op_ring_destroy (void*);
void     op_set_ring (void*, int32_t node, const void* ring);
void     op_set_input (void*, const float* l, const float* r);
const float* op_sinc_table (int best, int* len, int* inc);
#ifdef __cplusplus
}
#endif
