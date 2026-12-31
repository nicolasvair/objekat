// Prototype du moteur Rust — l'interface C entre le graphe (engine/, Rust) et ce qui touche à JUCE (host.cpp).
// Le moteur ne connaît ni JUCE, ni les fichiers : il reçoit des échantillons, un graphe, et une fonction
// « traite le plugin n ». Tous les temps sont en secondes, ceux de la timeline du projet (enfants de groupe compris).
#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

enum { OP_CLIP = 0, OP_GROUP = 1, OP_AUX = 2, OP_STEM = 3, OP_MASTER = 4, OP_FEED = 5, OP_INPUT = 6, OP_MIDI = 7, OP_KEYS = 8, OP_SEND = 9 };   // OP_SEND : un maillon d'un envoi, enfant du suivant puis de l'aux : ses plugins et la fenêtre de l'émetteur, la fenêtre d'un groupe traversé, le niveau (`source` : 1 = son gain est un fader, 0 = un niveau)
enum { OP_FX_PLUGIN = 0, OP_FX_COMPRESSOR = 1, OP_FX_INSTRUMENT = 2, OP_FX_GAIN = 3, OP_FX_PICK = 4, OP_FX_RACK = 5, OP_FX_MARK = 6 };   // MARK : ne fait rien, un envoi part d'ici (`id`)
enum { OP_TAP_INPUT = 0, OP_TAP_PRE = 1, OP_TAP_POST = 2, OP_TAP_MARK = 3 };

typedef struct OPSource { const float* ch[2]; int64_t frames; double sr; const void* stream; } OPSource;   // ch[1] nul = mono ; `stream` : lu par pages, `ch` ne sert pas

// Automations. `t` en secondes de timeline ; `c` = courbure du segment qui part du point, ±1 = marche.
typedef struct OPPoint { double t; float v, c; } OPPoint;
typedef struct OPCurve { int32_t param, num; const OPPoint* points; } OPCurve;   // gain : 0 dB, 1 pan, 2 muet ; compresseur : son rang dans p
typedef struct OPTick { int64_t t; int32_t off, len, turn, run, into, playing; } OPTick;     // une tranche de bloc, et l'instant où y lire les courbes (sur la grille : son vrai début est t + into)
enum { OP_TICKS = 64 };

typedef struct OPFx {
    int32_t kind, id;            // id : passé à `process`
    int32_t latency;             // échantillons, celle que le plugin annonce
    int32_t host, slot;          // host >= 0 : la chaîne tourne dans l'hôte, un bloc en avance
    float   p[6];                // compresseur : seuil, ratio, attaque ms, relâche ms, sortie dB ; gain : dB, pan, muet
    const struct OPFx* voices;   // rack : les chaînes des voix, bout à bout, chacune finie par son gain
    const int32_t* counts;       // rack : combien d'effets dans chaque voix
    int32_t num_voices, num_curves; const OPCurve* curves;
    const int32_t* lags;         // un par plugin automatisé de la chaîne : la latence cumulée jusqu'à sa sortie
    int32_t num_lags, key;       // choix de canal : `id` = 1 gauche, 2 droite, 3 somme ; key > 0 : son entrée latérale (OPSend.key), pour le premier plugin d'une chaîne
    uint64_t print;              // pour op_morph : ce qui fait de lui le même effet, son état compris (un plugin : son instance)
    const void* meter;           // nul, ou un op_meter : la valeur efficace de ce qui sort de lui
    void *ear_in, *ear_out; float ear_gain; int32_t pad;     // nuls, ou donnés à OPConfig.ear avant et après lui ; ear_gain : le gain que l'oreille doit défaire
} OPFx;

typedef struct OPMidi { int64_t at; uint8_t b[3], live; uint32_t src; } OPMidi;     // un message dans un bloc ; src : interne au moteur (le clip MPE d'où il vient)
typedef struct OPNote { double t; uint8_t b[3], pad[5]; } OPNote;    // un message d'un clip : secondes depuis son bord gauche (bouclé : depuis IN)
typedef struct OPPass { double at; const OPNote* midi; int32_t num, pad; } OPPass;   // les messages d'un clip à partir de `at`, secondes de la timeline du projet : aux mêmes instants, seules les hauteurs changent
enum { OP_POST = 2048 };                                            // messages par bloc vers un hôte

typedef struct OPKnot { double t, st; } OPKnot;    // vitesse : demi-tons, droite entre deux nœuds, `t` depuis le bord gauche, croissant
// Un groupe borné vu par son contenu : ses bords sur sa timeline, et la boucle (vide = aucune) dans le temps du contenu. Secondes.
typedef struct OPFold { double start, end, loop_in, loop_out; } OPFold;
typedef struct OPNode {
    int32_t kind, parent;        // parent : indice du groupe, du stem ou du master
    double  start, duration;
    int32_t source, muted;      // source : OP_MIDI, ce qui distingue un clip MPE des autres (0 = pas MPE : tout sur le canal 1) ; muted : 1 = muet ; 2 = entendu par ses seuls envois
    double  offset, speed;       // offset : secondes de SOURCE
    double  loop_in, loop_out;   // secondes de source (groupe : du temps de son contenu), vides = pas de boucle
    double  fade_in, fade_out;
    int32_t curve_in, curve_out;
    float   bend_in, bend_out, gain_db, pan;
    const OPFx* fx; int32_t num_fx;
    int32_t lead;                // avance d'une racine qui n'est pas le master (le double d'un nœud live)
    int32_t channels;            // OP_INPUT : `source` = premier canal de la carte, `channels` = 1 ou 2
    int32_t key;                 // pour op_adopt : paire = ce nœud, impaire = son double ; 0 = aucune
    const OPNote* midi; int32_t num_midi, num_curves;          // OP_MIDI : triés ; bouclé : loop_out - loop_in = la période, `offset` = où elle en est au bord gauche
    const OPCurve* curves;
    const OPKnot* warp; int32_t num_warp, reversed;            // courbe de vitesse (remplace `speed`) ; source lue à rebours, `offset` compté depuis sa fin
    const struct OPFold* folds; int32_t num_folds, meter_pre;       // les groupes bornés qui contiennent ce nœud, du plus grand au plus petit
    uint64_t print;              // pour op_morph : deux nœuds de même clé et de même empreinte jouent la même chose, gain, pan, envois et effets mis à part
    const void* meter;           // nul, ou un op_meter : la crête de ce qui sort de lui, après son gain (`meter_pre` : avant, comme le vu-mètre du Main de l'app)
    const OPPass* passes; int32_t num_passes, pad;             // OP_MIDI bouclé, ou dans un groupe bouclé : ses tours qui ne sonnent pas pareil, croissants, le premier = `midi` ; vide = tous pareils
} OPNode;

typedef struct OPSend { int32_t from, to, tap; float level_db; const OPCurve* curve; int32_t mark, bare, key, pad; uint64_t print; } OPSend;   // mark : l'effet MARK d'où il part ; bare : ni fenêtre ni niveau ; key > 0 : va à l'entrée latérale de l'effet qui porte ce numéro

typedef struct OPSlot { uint32_t* sreq; uint32_t* sdone; float* in[2]; float* out[2]; float* key[2]; OPTick* ticks; int32_t* num_ticks; OPMidi* midi; int32_t* num_midi; } OPSlot;   // ticks : OP_TICKS par plugin automatisé
typedef struct OPHost { uint32_t* req; int32_t* dead; const OPSlot* slots; int32_t num_slots, pad; } OPHost;

typedef struct OPConfig {
    double  sr;
    int32_t block, workers, spin, offline;
    int32_t compat;            // reproduit deux particularités de Tracktion (voir README), pour la comparaison
    const OPNode* nodes; const OPSend* sends; const OPSource* sources; const OPHost* hosts;
    int32_t num_nodes, num_sends, num_sources, num_hosts;
    const float* sinc; int32_t sinc_len, sinc_inc;     // table de libsamplerate (sincMedium ou sincBest)
    void* ctx;
    void (*process) (void* ctx, int32_t id, float* const* ch, const float* const* key, int32_t n, const struct OPMidi*, int32_t num_midi, const OPTick*, int32_t num_ticks, int64_t time, int32_t playing);      // time : la timeline à l'entrée du bloc
    void (*thread_start) (void* ctx, int32_t worker);
    void (*thread_stop) (void* ctx, int32_t worker);
    void (*ear) (void* ear, int32_t after, float gain, const float* const* ch, int32_t n);      // fil audio ; nul : personne n'écoute
} OPConfig;

void*   op_create  (const OPConfig*);
float   op_curve_value (const OPPoint*, int32_t num, double t);
double op_warp_source (const OPKnot*, int32_t n, double t);   // secondes de source parcourues
int32_t op_preroll (void*);                            // blocs à jouer avant le départ pour amorcer les latences
// Un long fichier, lu par pages (disk.rs). `read` (un seul fil à la fois n'est PAS garanti) remplit `n` images dans chaque canal, 0 = refusé ; `drop` rend `ctx`, depuis
// n'importe quel fil. `dev` : le disque, chacun a ses fils. `op_prefetch` rend le nombre de pages qui manquent encore ; `map` nulle = celle du moteur.
const void* op_stream_create (int64_t frames, int32_t ch, int64_t dev, int32_t (*read) (void*, int64_t from, int32_t n, float* const*), void (*drop) (void*), void* ctx);
void op_stream_release (const void*);
uint32_t op_stream_failed (const void*);     // combien de lectures ce fichier a refusées
void op_stream_stats (int64_t out[4]);       // octets en mémoire, pages lues, refus du disque, pages rendues muettes
int32_t op_prefetch (const void* engine, const void* map, int64_t clock, int32_t span);
int32_t op_process (void*, int64_t clock, float* l, float* r, uint64_t deadline);  // rend le nombre de chaînes en retard ou mortes
void     op_output (void*, int32_t node, float* l, float* r);      // une autre sortie du même bloc : une paire de la carte
int32_t op_adopt (void* dst, void* src, int64_t clock, int32_t edit);                         // dst continue ce que src a laissé à cette horloge
int32_t op_reach (const OPNode* nodes, int32_t num_nodes, const OPSend* sends, int32_t num_sends, int32_t node, int32_t* worst);   // retard jusqu'à la sortie de ce qui entre dans `node` ; worst[2] : l'effet qui en prend le plus, et combien
void    op_handoff (void* dst, void* src);              // dst repart ailleurs, après un silence : les notes tenues et les effets internes suivent
// Même chose quand le graphe a changé (morph.rs) : ce qui est touché est raccordé en un bloc, le reste continue au bit près.
int32_t op_morph_prepare (void* dst, void* src, int32_t* twice);                // à l'avance, anneaux posés ; rend le nombre de nœuds touchés ; twice : ceux dont les plugins verront un bloc deux fois
int64_t op_morph (void* dst, void* src, int64_t clock, int32_t prime);             // rend l'horloge jusqu'où dst se sert encore de src
void    op_morph_end (void*);                           // avant de détruire src : dst l'oublie. Pas pendant qu'il tourne
void    op_set_gain (void*, int32_t node, float db, float pan);                  // depuis n'importe quel fil
int32_t op_node_silent (void*, int32_t node);          // diagnostic : le nœud s'est-il tu faute d'hôte au dernier bloc ?
void    op_destroy (void*);
// Deux tailles de bloc : un moteur au gros bloc écrit des anneaux en avance, un moteur au petit bloc les lit (OP_FEED).
void*    op_ring_create (int32_t len);
uint32_t op_ring_missed (const void*);
void     op_ring_rewind (const void*, int64_t clock);  // un geste de transport refait ce qui était prêt d'avance
void     op_ring_destroy (void*);
// La table horloge -> timeline (map.rs). Avec elle, la position donnée à op_process est une HORLOGE, qui ne recule que
// pour refaire une avance ; sans elle, l'horloge est la timeline.
typedef struct OPSeg { int64_t clock, time, loop_in, loop_out; int32_t playing, pad; } OPSeg;
void*    op_map_create (void);
void     op_map_destroy (void*);
void     op_map_push (const void*, const OPSeg*);
int64_t  op_map_time (const void*, int64_t clock, int32_t* playing);
int32_t  op_map_journal (const void*, int64_t a, int64_t b, int64_t* out, int32_t cap);   // couples (horloge, timeline)
void     op_set_map (void*, const void* map);
void     op_set_ring (void*, int32_t node, const void* ring);
// Le clavier en direct : un fil MIDI dépose (horloge d'arrivée, message), le nœud OP_KEYS relève.
void*    op_midi_in_create (void);
void     op_midi_in_destroy (void*);
int32_t  op_midi_in_push (const void*, int64_t clock, uint8_t a, uint8_t b, uint8_t c);
void     op_midi_in_mute (const void*, int32_t off);
void     op_set_keys (void*, int32_t node, const void* midi_in);
void     op_set_input (void*, const float* const* ch);
int32_t  op_node_lead (void*, int32_t node);
// L'enregistrement (rec.rs) : l'image f d'un fichier est à l'horloge c0 + f. `delay` = latences d'entrée + de sortie.
void*    op_rec_open (const char* const* paths, const int32_t* first, const int32_t* count, int32_t n, double sr, double ring_seconds, int64_t delay);   // arme
void     op_rec_start (const void*, int64_t c0);
void     op_rec_place (const void*, int64_t frames);
void     op_rec_push (const void*, int64_t clock, const float* const* input, int32_t n);     // fil audio
void     op_rec_stop (const void*, int64_t c1);
int32_t  op_rec_status (const void*);                                                         // 0 en cours, 1 complet, < 0 -errno
void     op_rec_stall (const void*, int64_t ms);
void     op_rec_min_free (int64_t mb);      // test : seuil de place libre (50 Mo)
void     op_rec_close (void*, int64_t* frames, int64_t* lost);
// Les vu-mètres (meter.rs) : un niveau par bloc, daté à l'horloge où il s'entend. Partagés entre moteurs, ils leur survivent.
void*    op_meter_create (void);
void     op_meter_destroy (void*);
void     op_meter_on (const void*, int32_t on);
void     op_meter_clear (const void*);
float    op_meter_read (const void*, int64_t now, int64_t most);     // le plus fort de ce qui s'est entendu depuis la dernière lecture, linéaire
const float* op_sinc_table (int best, int* len, int* inc);
#ifdef __cplusplus
}
#endif
