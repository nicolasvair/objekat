#ifndef OBJEngineCore_h
#define OBJEngineCore_h

#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>   // NSEvent : @see setPluginKeyFallback:

// Données de transfert Swift → C++. Zéro type JUCE/Tracktion visible en Swift.
@interface OBJSoundObjectData : NSObject
@property (nonatomic, strong) NSString* filePath;
@property (nonatomic) double startTime;   // secondes dans l'Edit
@property (nonatomic) double duration;    // 0 = longueur réelle du fichier
@property (nonatomic) float  volume;      // gain en dB (-96 … +40 ; -96 = silence/mute)
@property (nonatomic) float  pan;         // -1.0 – +1.0
@property (nonatomic) double fadeIn;        // secondes (0 = pas de fade)
@property (nonatomic) double fadeOut;       // secondes (0 = pas de fade)
@property (nonatomic) double sourceOffset;  // offset dans le fichier source (point I Sonothèque, 0 = début)
@property (nonatomic) NSInteger lane;       // lane timeline : donnée d'AFFICHAGE. Le moteur ne
                                            // s'en sert que comme clé d'allocation de piste, via
                                            // la politique du pool (@see trackSlotForKey:).
@property (nonatomic) NSInteger channelMode; // choix de canal d'un clip stéréo : 0 LR, 1 L, 2 R, 3 C
                                            // (@see updateChannelMode:forID:). 0 = pas de plugin.
@end

@class OBJAudioDeviceSnapshot;   // déclarée après OBJEngineCore : placée plus haut, ses annotations
                                 // nullable avanceraient la première du fichier et réveilleraient
                                 // -Wnullability-completeness sur toutes les lignes qui précèdent.

@interface OBJEngineCore : NSObject

/// Coupe l'ouverture de la carte son pour TOUTE instance créée ensuite (`--no-audio`).
/// À poser avant la première construction : c'est `init` qui ouvre le périphérique.
+ (void)setAudioDisabled:(BOOL)disabled;

/// `--virtual-audio[=in:4,out:2,sr:48000,bs:256,inlat:64,outlat:96,splitin:0]`: replaces EVERY sound card with
/// a virtual one paced on the wall clock, with synthetic inputs (@see OBJVirtualAudioDevice.h).
/// Same rule as above — set before the first construction. `--no-audio` wins over it. Nothing the
/// virtual card does is ever written to Settings.xml.
+ (void)setVirtualAudio:(BOOL)on spec:(NSString* _Nullable)spec;
+ (BOOL)isVirtualAudio;
/// Blocks of sound cut since the launch because the computer could not keep up (@see Shared/OBJOverload.h).
+ (NSUInteger)overloadCutCount;
/// Who chooses the card or the buffer about to be set: a script's choice is applied and never remembered (M-AUD-02).
+ (void)noteCardChosenByScript:(BOOL)byScript bufferOnly:(BOOL)bufferOnly;

/// `--virtual-midi`: adds ONE in-process MIDI input, "OBJ Virtual MIDI", that `-sendVirtualMidiEvents:` feeds,
/// so MIDI recording can be tested with no hardware. Same rule as above — set before the first construction.
/// The MIDI device settings (`virtualmididevices`, `midiin`, `virtualmidiin`) never reach Settings.xml (with or
/// without the flag: the computer keyboard's input is a virtual device too).
+ (void)setVirtualMidi:(BOOL)on;
+ (BOOL)isVirtualMidi;

// Edit live — muté incrémentalement, jamais reconstruit
- (void)addSoundObject:(OBJSoundObjectData*)data withID:(NSString*)uuid;
- (void)removeSoundObjectWithID:(NSString*)uuid;
// A source file changed on disk. Re-reads its info (length, channels) and throws away the renders
// the engine derived from it (the reversed copy, the proxy of a compressed format), whose names
// carry NO mtime and would otherwise be picked up again for the new content. The caller then
// re-creates the clips (removeSoundObject + addSoundObject), which is what makes the engine
// really play the new file. Main thread. No engine patch involved.
- (void)refreshSourceFileAtPath:(NSString*)path;
// The project folder moved: every live clip that reads a file under one of `oldFolders` (the spellings of
// ONE folder) is re-aimed at the same file under `newFolder`, in place — chain, plugins and routing stay.
// Not for an ARA clip: the caller takes its source off first. Main thread.
- (void)relocateSourceFilesFrom:(NSArray<NSString*>* _Nonnull)oldFolders to:(NSString* _Nonnull)newFolder;
// loopRangeStart/loopRangeEnd : bornes IN/OUT de la boucle en SECONDES FICHIER (repère
// sourceOffset), ignorées si loopEnabled=NO. @see [[loop-item-plan]]
- (void)updatePosition:(double)startTime duration:(double)duration sourceOffset:(double)sourceOffset loopEnabled:(BOOL)loopEnabled loopRangeStart:(double)loopRangeStart loopRangeEnd:(double)loopRangeEnd forID:(NSString*)uuid;
- (void)updateVolume:(float)volume pan:(float)pan forID:(NSString*)uuid;
- (void)updateFadeIn:(double)fadeIn fadeOut:(double)fadeOut forID:(NSString*)uuid;
// Les FORMES des deux fondus, posées à part de leurs longueurs : tout geste qui déplace ou
// redimensionne un objet repose sa fenêtre, et n'a rien à dire de la forme (@see setCurves).
// Codes miroir de `FadeShape.engineCode` côté Swift ; les deux `amount` (0…1) disent de COMBIEN
// la courbe s'écarte de la droite, la forme disant de quel côté.
- (void)updateFadeCurvesIn:(int)curveIn amountIn:(float)amountIn out:(int)curveOut amountOut:(float)amountOut forID:(NSString*)uuid;
// Les LONGUEURS seules, posées sur le plugin de fin de chaîne sans toucher à la fenêtre : c'est
// l'aperçu SONORE d'un fondu pendant qu'une main le tire (@see EditViewModel.previewFade). Deux
// doubles écrits, rien de reposé, rien de recompilé — d'où son coût, qui autorise l'appel à
// chaque image du geste, là où updateFadeIn:fadeOut: relit la position du clip et, pour un
// groupe, repose toute la fenêtre.
- (void)previewFadesIn:(double)fadeIn out:(double)fadeOut forID:(NSString*)uuid;
// Choix de canal d'un clip STÉRÉO, en lecture : 0 = LR (le clip tel quel), 1 = L (canal gauche
// sur les deux côtés), 2 = R, 3 = C (somme mono (L+R)/2 sur les deux côtés). Un plugin de service
// en tête de la chaîne du clip, qui n'existe que pour un mode différent de LR. Sans effet sur ce
// qui n'est pas un clip audio. `channelModeForID:` relit ce que le moteur joue VRAIMENT (0 si
// aucun plugin) — c'est ce que les tests comparent au modèle.
- (void)updateChannelMode:(NSInteger)mode forID:(NSString*)uuid;
- (NSInteger)channelModeForID:(NSString*)uuid;
- (void)updateIsReversed:(BOOL)reversed forID:(NSString*)uuid;
- (void)updateSpeedRatio:(double)ratio forID:(NSString*)uuid;
// La courbe de vitesse d'un clip audio (patch moteur 0055, @see SpeedWarp.swift) : nœuds
// "t:st;t:st;…" en secondes LOCALES à l'objet (repère du modèle) et en demi-tons ; nil = vitesse
// fixe. Sous courbe, la vitesse du clip est 1 et la lecture passe par W(t). Appeler AVANT
// updatePosition, qui pose l'offset et décale les nœuds de la tête passée sous le zéro.
- (void)setSpeedWarp:(nullable NSString*)knots forID:(NSString*)uuid;
// Change la lane d'un objet top-level : son clip passe sur la piste porteuse de la lane cible
// (le clip et ses plugins survivent au déplacement). Sans effet pour un enfant de groupe, qui
// vit dans le container de son groupe et non sur une piste.
- (void)setLane:(NSInteger)lane forID:(NSString*)uuid;

// MARK: - MIDI
// addMidiClip : crée un ContainerClip dont l'unique enfant est un clip MIDI, posé comme tout
//   objet sur la piste de sa lane (ou dans le container de son groupe). Même chaîne qu'un clip
//   audio — fader ObjGain + fenêtre/fade — l'instrument en tête. `data.filePath`/`sourceOffset`
//   sont ignorés, `data.lane` non. L'instrument et les FX s'ajoutent ensuite via setInstrument /
//   compileUserRack.
// setMidiNotes : remplace les notes du clip MIDI. Chaque dict : @{@"pitch":@int (0-127),
//   @"start":@double, @"length":@double (en BEATS), @"velocity":@int (0-127)}. `expressions` : les
//   contrôleurs du clip, un dict par type : @{@"type":@int (CC 0-127, 0x1004 pression d'une note,
//   0x1005 bend, 0x1007 pression), @"note":@int (0x1004), @"points":@[beat, valeur, beat, valeur…]}.
// setInstrument : insère l'instrument virtuel en TÊTE de la chaîne du container (index 0).
//   pluginInfo : @{@"identifier":…, @"format":…, @"name":…, @"pluginKey":… (id d'instance)}.
//   Remplace l'instrument courant. Retourne le pluginKey enregistré (éditeur/params) ou nil.
// removeInstrumentForObjectID : retire l'instrument (index 0) s'il existe.
- (void)addMidiClip:(OBJSoundObjectData*)data withID:(NSString*)uuid;
- (void)setMidiNotes:(NSArray<NSDictionary*>*)notes expressions:(NSArray<NSDictionary*>*)expressions forID:(NSString*)uuid;
// setMidiLoop : le motif de notes entre [startBeats, endBeats] (BEATS — le clip MIDI convertit
// lui-même via le tempo de l'édit) se répète tant que la fenêtre de l'objet le dépasse.
// `enabled=NO` désactive. @see [[loop-item-plan]]
// `phaseBeats` : où en est le motif au bord gauche du clip (0 = il y joue IN).
- (void)setMidiLoop:(BOOL)enabled startBeats:(double)startBeats endBeats:(double)endBeats
         phaseBeats:(double)phaseBeats forID:(NSString*)uuid;
// setMidiClipMuted : mute NATIF du te::MidiClip (propriété `mute` du clip, lue en temps réel par le
// graphe — LiveClipLevel). Distinct du fader ObjGain que le modèle pilote pour un clip à instrument.
// Un clip MIDI sans instrument propre ne peut pas être coupé au fader (rien à atténuer : il ne produit
// pas d'audio, ses notes remontent à l'instrument de l'hôte), d'où cette porte. isMidiClipMutedForID
// en est la relecture ; hasMidiClipForID dit si `uuid` désigne un clip MIDI du moteur.
// @see plan_groupes_midi.md (E0 / E3)
- (void)setMidiClipMuted:(BOOL)muted forID:(NSString*)uuid;
- (BOOL)isMidiClipMutedForID:(NSString*)uuid;
- (BOOL)hasMidiClipForID:(NSString*)uuid;
- (NSString* _Nullable)setInstrument:(NSDictionary*)pluginInfo
                          forObjectID:(NSString*)uuid
                             stateXML:(NSString* _Nullable)stateXML;
- (void)removeInstrumentForObjectID:(NSString*)uuid;
// setInstruments : plusieurs instruments EN PARALLÈLE (un bloc parallèle en tête, une branche par
// instrument, sorties sommées). 1 = setInstrument, 0 = retrait. Chaque dict comme setInstrument (+ `stateXML`).
// Rend les pluginKey enregistrés, dans l'ordre.
- (NSArray<NSString*>*)setInstruments:(NSArray<NSDictionary*>*)infos forObjectID:(NSString*)uuid;

// Outil Ciseaux — retourne YES si le split a réussi
// Le clip original est raccourci à [origStart, splitTime].
// Un nouveau clip [splitTime, origEnd] est créé sous newID avec le bon offset fichier.
- (BOOL)splitSoundObjectWithID:(NSString*)uuid
                        atTime:(double)splitTime
                         newID:(NSString*)newID;

// Bus de stem — FolderTrack par stem
// createStemBus  : crée un FolderTrack pour le stem (appel unique à l'init du stem).
// disbandStemBus : remonter les membres au top-level et supprimer le FolderTrack.
// assignObjects:toStemID: : déplace les AudioTracks des objets dans le FolderTrack du stem.
// moveObject:fromStemID:toStemID: : réaffecte un objet d'un stem à un autre (nil = Main).
- (void)createStemBus:(NSString*)stemID;
- (void)disbandStemBus:(NSString*)stemID memberIDs:(NSArray<NSString*>*)memberIDs;
- (void)assignObjects:(NSArray<NSString*>*)objectIDs toStemID:(NSString*)stemID;
- (void)moveObject:(NSString*)objectID
       fromStemID:(NSString* _Nullable)oldStemID
         toStemID:(NSString* _Nullable)newStemID;

// Mixer : VU des stems et du master (sortie générale). Un bus n'a pas de niveau à lui (M-MIX-11).
// audioLevelForStem / audioLevelForMaster : niveau 0..1 (RMS -60..0 dB), à poller pour le VU.
- (float)audioLevelForStem:(NSString*)stemID;
- (float)audioLevelForMaster;

// Routage du bus vers le Main (master). YES = sortie du FolderTrack vers le device par défaut
// (sommé dans le Main, défaut) ; NO = sortie détachée (le bus ne contribue plus au Main ; son VU,
// pris en amont dans le pluginList du folder, reste lisible). Sans effet sur le Main lui-même.
- (void)setStemRouteToMain:(BOOL)routeToMain stemID:(NSString*)stemID;

// Pas de mute de bus ici : muter un stem se fait objet par objet, en poussant -96 dB sur leurs
// faders (EditViewModel+Audibility). Couper la sortie du FolderTrack laissait les taps d'envoi
// de ses objets — prélevés en fin de chaîne, donc en amont du bus — continuer d'alimenter les
// aux : la réverbe d'un stem muté sonnait encore dans le Main.

// INC 2 — chaîne FX par bus : le rack user d'un stem (FolderTrack) ou du master se compile
// via compileUserRackForObjectID: en passant l'UUID du stem (ou la clé du Main). Déclare quelle
// clé représente le Main → userPluginListForKey: la route sur getMasterPluginList().
- (void)setMasterStemKey:(NSString*)mainStemID;

// Groupes audio — modèle FolderTrack submix (refactor « 1 clip = 1 track, groupe = bus »).
// Un groupe = un FolderTrack submix SANS position timeline (identité timeline = pur modèle Swift).
// Ses enfants sont des AudioTracks normaux (créés par addSoundObject) déplacés DANS le folder ;
// un sous-groupe = un FolderTrack déplacé DANS le folder parent (imbrication native Tracktion).
//   createGroupFolder        : crée le FolderTrack submix (bus FX/gain) du groupe.
//   assignObject:toGroupFolder: déplace la piste de l'objet (clip OU sous-groupe) dans le folder.
//   disbandGroupFolder       : remonte les membres directs au parent du folder, puis le supprime.
//   removeGroupFolder        : supprime le folder (les descendants doivent être retirés avant).
- (void)createGroupFolder:(NSString*)groupID;
- (void)createGroupFolder:(NSString*)groupID lane:(NSInteger)lane;
- (void)assignObject:(NSString*)objectID toGroupFolder:(NSString*)groupID;
- (void)disbandGroupFolder:(NSString*)groupID memberIDs:(NSArray<NSString*>*)memberIDs;
- (void)removeGroupFolder:(NSString*)groupID;
// Fenêtre + fades du groupe (bornes [start,end] + fadeIn/fadeOut en secondes edit) →
// plugin ObjWindowFade en fin de chaîne du folder. Gate non-destructif + fade post-bus.
// `loopEnabled` : le motif entre [loopStart,loopEnd] (secondes EDIT ABSOLUES, même repère que
// start/end — c'est celui du ContainerClip) se répète tant que [start,end] le dépasse, au lieu
// de laisser du silence — sans objet pour un groupe infini (pas de fenêtre). @see [[loop-item-plan]]
- (void)updateGroupWindow:(NSString*)groupID
                    start:(double)startSecs
                      end:(double)endSecs
                   fadeIn:(double)fadeInSecs
                  fadeOut:(double)fadeOutSecs
              loopEnabled:(BOOL)loopEnabled
                loopStart:(double)loopStartSecs
                  loopEnd:(double)loopEndSecs;

// AUX — returns temporels génériques (objet « reçoit-seulement »), INTERNES à un groupe.
// createAux        : ContainerClip marqué bus d'aux ; il ne joue pas de contenu, il somme les
//                    envois qui le visent, puis passe sa chaîne de FX et ses fades.
// updateAuxWindow  : bornes [start,end] + fadeIn (entrée) / fadeOut (queue, sortie).
// removeAux        : supprime le container aux ET les envois qui le visaient.
// Les ENVOIS sont posés par la transaction du pont (voir plus bas) ; la portée est celle du modèle
// (@see EditViewModel.canRouteSend, BridgeScope).
- (void)createAux:(NSString*)auxID lane:(NSInteger)lane;
- (void)createAux:(NSString*)auxID;   // compat : lane 0
- (void)updateAuxWindow:(NSString*)auxID
                  start:(double)startSecs
                    end:(double)endSecs
                 fadeIn:(double)fadeInSecs
                fadeOut:(double)fadeOutSecs;
- (void)removeAux:(NSString*)auxID;
- (void)setSendLevel:(NSString*)senderID toAux:(NSString*)auxID levelDb:(float)levelDb;

// SENDS ON THE BRIDGE (patch 0039, docs/plan_sends_rework.md). Since INC 1 every send goes through
// the audio bridge, in one transaction with the sidechain taps (beginBridgeSync … commitBridgeSync):
// ensureBridgeSend lays (or confirms) ONE send — an engine-only plugin at the end of the sender's
// chain carrying the level — and commitBridgeSync removes the ones that were not confirmed and
// rewrites each aux's list of sends. The scope is the model's (BridgeScope): the engine lays what it is
// told. ensureBridgeSend returns 0 = not laid (aux not born yet / no chain), 1 = laid and already
// there, 2 = laid with a NEW plugin (the caller pushes the automation curves again), -1 = refused: the
// sender's plugin list is full (the model shows it as `chainFull`).
//   setSendLevel     : hot (the plugin smooths the ramp), no rebuild.
//   setSendGated     : the audibility gate of a send (a group's mute acts downstream of the tap), hot.
// `position`: where the send sits in its sender's list — 0 the end of the chain, taken after the fader, 1 the end, taken before it, 2 input,
// 3 in the chain (placed per the order of the last compile, @see OBJBridgeSendPlugin.h). The actual move
// is made by the transaction's commit and by every compile of the sender's chain, so that a recompile and
// a sync cannot fight over the order.
//
// INC 3 — a send can CARRY plugins (docs/plan_sends_rework.md §D.2.A). The materialisation rule: a
// send's engine plugin exists iff the send is ALIVE or carries plugins; `alive:NO` lays it disabled
// (its plugins stay loaded with their editors, nothing is processed, the aux has no reader for it). The
// CONTENT of a send (its plugins) is the compile's (`compileUserRackForObjectID:tree:sendChains:…`);
// this transaction owns the ROUTE only. retargetBridgeSend re-keys a send onto another aux IN PLACE
// (plugin, level curve and carried plugins kept, no instance re-created); call it BEFORE the sync that
// follows the model change. NO = nothing to re-key, the sync removes and lays as before.
- (NSInteger)ensureBridgeSendFrom:(NSString* _Nonnull)senderID toAux:(NSString* _Nonnull)auxID levelDb:(float)levelDb gated:(BOOL)gated position:(NSInteger)position alive:(BOOL)alive follows:(BOOL)follows groups:(NSArray<NSString*>* _Nonnull)groups;
// `follows` / `groups` (M-MIX-14, S-MIX-16): the send follows the volume and the pan of its object, and of the groups between
// the object and the aux (`groups`, nearest first), whose window and fades act on it in any case.
// setFollowMix: the values of ONE object, as the MODEL holds them (never the listening's), for the sends that take them
// from there. Hot. The points are those of setAutomationCurve (edit time), empty = the value rules. @see OBJFollowMix.h
- (void)setFollowMixForID:(NSString* _Nonnull)uuid gainDb:(float)gainDb pan:(float)pan gainPoints:(NSArray<NSDictionary<NSString*, id>*>* _Nonnull)gainPoints panPoints:(NSArray<NSDictionary<NSString*, id>*>* _Nonnull)panPoints;
- (BOOL)retargetBridgeSendFrom:(NSString* _Nonnull)senderID oldAux:(NSString* _Nonnull)oldAuxID newAux:(NSString* _Nonnull)newAuxID;
- (void)setSendGated:(BOOL)gated from:(NSString* _Nonnull)senderID toAux:(NSString* _Nonnull)auxID;
// The solo of an aux: the objects heard ONLY through their sends. Each one's DIRECT output is cut at the
// tail of its chain (its window-fade's dry gate; the fader stays open, so its sends keep tapping it) and
// its post-fader sends are laid before that gate. The whole set, every time (the engine diffs it); a
// send that has to move costs one rebuild. @see EditViewModel+Audibility (`wetOnlySenders`)
//
// A key SOURCE left out by a solo is one of them too (S-MIX-25), and may be a STEM: the gate then sits behind its tap,
// so that the key goes on. setShutKeySourceIDs: is the opposite — the key alone is cut (S-MIX-26: a muted group above).
- (void)setWetOnlyObjectIDs:(NSArray<NSString*>* _Nonnull)ids;
- (void)setShutKeySourceIDs:(NSArray<NSString*>* _Nonnull)ids;

// MARK: - Bake — rendu offline
// FORMAT DU FICHIER = EXTENSION de `filePath` : `.flac` → FLAC (entier 16 ou 24 bits, 24 par
// défaut — JAMAIS le 32 flottant du WAV : ce que le moteur rend au-delà de 0 dBFS y est écrêté,
// d'où `takeRenderPeakForFilePath:`), toute autre extension → WAV (32 bits flottant). Vaut pour les
// quatre rendus de piste ci-dessous et pour l'export du mix.
// Rend la sortie complète du sous-mix d'un groupe (FolderTrack + sous-pistes : dry, bus FX,
// returns d'aux internes) dans un fichier wave, EN TÂCHE DE FOND : rendu sur une COPIE de l'Edit
// (rôle forRendering → ne touche jamais le graphe live), via EditRenderer async sur son propre
// thread. La lecture et l'édition continuent normalement pendant le rendu. `completion` est
// appelé sur le main thread avec YES/NO une fois le wave écrit (ou en cas d'échec). Le détach/
// bypass se font sur la copie (jetée à la fin) — l'Edit live est intact, rien à restaurer.
- (void)renderGroupToFileAsync:(NSString*)groupID
                      filePath:(NSString*)filePath
                         start:(double)startSecs
                           end:(double)endSecs
                    completion:(void(^)(BOOL ok))completion;

// Bake d'un CLIP simple (tâche de fond) : rend sa chaîne de FX user en un wave, en bypassant son
// fader (ObjGain) et en neutralisant ses fades natifs (gardés live sur le clip baké). Même
// mécanique de fond (copie d'Edit) que le bake de groupe. `completion` sur le main thread.
- (void)renderClipToFileAsync:(NSString*)clipID
                     filePath:(NSString*)filePath
                        start:(double)startSecs
                          end:(double)endSecs
                   completion:(void(^)(BOOL ok))completion;

// Rendu « JUSTE L'OBJET » (retouche externe) : l'objet avec tout ce qui lui appartient — ses FX,
// son gain et son pan, ses fondus et sa fenêtre, sa vitesse — mais SANS la chaîne de ses groupes
// parents, SANS stem ni master, SANS aux ni envois. Contrairement au bake, la queue de chaîne de
// l'objet (fader + fenêtre/fondus) n'est PAS bypassée : c'est ce qui fait que le fichier, relu à
// la place de l'objet, sonne comme lui seul (même niveau, même position). La plage est écrite
// à l'échantillon près (pas de marge de queue), à `sampleRate` / `bitDepth` (24 : entier), sans
// dither. Même mécanique de fond que le bake (copie d'Edit) ; `completion` sur le main thread.
// L'audibilité de l'objet (mute, solo d'autres objets) est celle du graphe VIVANT : à l'appelant
// de poser un solo direct sur l'objet avant l'appel s'il doit sonner malgré elle.
- (void)renderObjectAloneToFileAsync:(NSString* _Nonnull)objectID
                            filePath:(NSString* _Nonnull)filePath
                               start:(double)startSecs
                                 end:(double)endSecs
                          sampleRate:(double)sampleRate
                            bitDepth:(NSInteger)bitDepth
                          completion:(void(^ _Nonnull)(BOOL ok))completion;

// Rendu du CONTENU d'un objet consolidé (étage d'instance). La racine du contenu est entièrement du
// contenu : son fader (gain, pan, mute), sa fenêtre, ses fondus, sa boucle et ses FX sont CUITS dans
// le fichier, qui revient à la même place sans rien réappliquer. Comme le rendu « juste l'objet »
// (sans groupes parents, sans stem ni master, sans aux ni envois ; plage écrite à l'échantillon
// près, à la fréquence de la carte, 32 bits flottant), avec trois différences :
//   • RIEN n'est coupé sur la cible : sa fenêtre / ses fondus (ObjWindowFade) restent actifs et
//     l'étendue de son container n'est PAS ouverte — la fenêtre de la racine fait partie du rendu ;
//   • les faders (ObjGain) de la cible ET de tout son contenu sont FORCÉS sur le clone aux valeurs du
//     MODÈLE (`faders`) : sur le graphe vivant ils portent aussi le mute de stem et le solo ailleurs
//     (engineVolume), qui ne doivent jamais entrer dans le wave. Une entrée par objet :
//     @{@"id": uuid, @"gainDb": float, @"pan": float, @"muted": BOOL (mute PROPRE de l'objet : −96 dB,
//     courbe écartée), @"gainCurve": [@{@"t" (secondes edit), @"v" (dB), @"c"}] (courbe de gain du
//     modèle, que le solo écarte du graphe vivant)}. L'entrée de la cible est obligatoire : sans
//     elle (ou si son fader est inconnu) le rendu est refusé ;
//   • les groupes ancêtres, eux, restent rendus transparents et ouverts, comme pour un bake.
// La plage attendue est [début de la racine, début + durée]. Même mécanique de fond que le bake.
- (void)renderConsolidateContentToFileAsync:(NSString* _Nonnull)objectID
                                   filePath:(NSString* _Nonnull)filePath
                                      start:(double)startSecs
                                        end:(double)endSecs
                                     faders:(NSArray<NSDictionary*>* _Nonnull)faders
                                 completion:(void(^ _Nonnull)(BOOL ok))completion;

// Avancement (0…1) du bake EN COURS de cet objet — l'identifiant passé à renderGroupToFileAsync: /
// renderClipToFileAsync:. -1 si le moteur ne connaît aucun rendu de cet objet (pas encore lancé,
// déjà terminé). À poller depuis le thread principal pour un indicateur déterminé : c'est le
// même compteur que `exportProgress`, tenu par l'EditRenderer.
- (float)renderProgressForObject:(NSString*)objectID;

// Interrompt le bake EN COURS de cet objet (même identifiant). Le thread de rendu voit le drapeau,
// s'arrête et appelle la completion avec NO — c'est là que tout se nettoie (comme cancelExport).
// Sans effet si aucun rendu de cet objet ne tourne.
- (void)cancelRenderForObject:(NSString*)objectID;

// MARK: - Export — rendu du MIX COMPLET
//
// Rend la sortie générale de l'Edit — toutes les pistes, tous les bus de stems, chaîne de
// mastering et fader master compris — dans un wave. Aucune liste blanche de clips ni de pistes :
// on veut TOUT ce qui sonne.
//
// DEUX RÉGIMES, choisis par `onEditCopy` — c'est le seul vrai arbitrage de cet export :
//
//   • YES — COPIE. On clone l'Edit en rôle forRendering et on rend le clone ; la lecture et
//     l'édition continuent pendant ce temps. Prix à payer : le clone INSTANCIE tous les AU du
//     projet sur le thread principal avant de rendre la main. Un bake s'en tire en ne chargeant
//     que sa chaîne (@see OBJRenderPluginFilter) ; un export ne le peut pas — il rend justement
//     tout le reste. Sur un projet chargé en AU, c'est plusieurs secondes d'interface figée
//     AVANT même que le rendu commence. (Optimisation identifiée et pas encore faite : borner ce
//     chargement aux clips que la fenêtre IN-OUT fait sonner — voir le commentaire détaillé sur
//     la branche `onEditCopy` dans OBJEngineCore.mm.)
//
//   • NO — DIRECT. On rend l'Edit VIVANT, avec les plugins déjà instanciés : le rendu démarre
//     immédiatement. En échange, l'Edit est retiré du device manager le temps du rendu (la
//     lecture s'arrête et reprend à la fin) et le projet ne doit PAS être modifié pendant ce
//     temps — le graphe de rendu lit les mêmes objets que l'éditeur. À l'appelant de le dire à
//     l'utilisateur ; le moteur, lui, ne verrouille rien.
//
// Dans les deux cas le rendu lui-même tourne sur son propre thread : avancement et annulation
// fonctionnent pareil.
//
// `sampleRate` est la fréquence de RENDU (le graphe entier tourne à cette fréquence, plugins
// compris) et `bitDepth` vaut 16, 24 ou 32 (32 = flottant ; en FLAC, 16 ou 24 seulement, tout autre
// nombre vaut 24). `dithering` est indépendant de la
// profondeur — c'est un choix, pas une conséquence : bruit de dispersion ajouté avant la
// quantification pour casser la distorsion de troncature. Sans effet en 32 bits flottant, où
// rien n'est quantifié.
// `completion` est appelé sur le main thread : `ok` = NO porte un message d'erreur lisible
// (échec d'écriture, projet muet, ou « Cancelled » après cancelExport).
//
// Un seul export à la fois : un appel pendant qu'un export tourne est refusé (completion NO).
//
// NS_SWIFT_UI_ACTOR déclare ce que fait déjà l'implémentation : le completion est marshalé sur
// le thread principal (juce::MessageManager::callAsync). Sans cette annotation, Swift importe
// le bloc comme non isolé et refuse d'y toucher au view-model.
- (void)exportMixToFileAsync:(NSString*)filePath
                       start:(double)startSecs
                         end:(double)endSecs
                  sampleRate:(double)sampleRate
                    bitDepth:(NSInteger)bitDepth
                   dithering:(BOOL)dithering
                  onEditCopy:(BOOL)onEditCopy
                  completion:(void(^)(BOOL ok, NSString* _Nullable errorMessage))completion
                  NS_SWIFT_UI_ACTOR;

// A FILE IGNORES THE SOLO (docs/spec, S-EXP-04), and the solo is written in the live tree: the engine asks the app to
// lift it (YES) right before it reads that tree for an export, and to put it back (NO) right after — in the same stretch
// of the main thread for a copy, at the end of the render for a direct one. Never called for a bake or an object alone.
@property (nonatomic, copy, nullable) void (^onExportLiftsSolo)(BOOL lifted);

// MARK: Export — copies figées (file d'exports)
//
// Le rendu SUR COPIE se fait en trois temps (geler, cloner, rendre) ; ces appels exposent le premier
// et le troisième pour qu'un export puisse être préparé maintenant et rendu plus tard, sur un projet
// qui a entre-temps été modifié, fermé ou remplacé par un autre onglet.
//
// `freezeExportSnapshotForRanges:` lit l'Edit vivant UNE fois (états de plugins vidés, plugins de
// clips à charger par plage, copie nettoyée de l'arbre, archives ARA, trims) et garde le résultat
// sous un identifiant. `ranges` = une paire @[début, fin] (secondes) par rendu à venir : un lot de
// régions fait UN gel avec une plage par région (la portée de chargement des plugins est propre à
// chaque plage ; les archives ARA suivent l'UNION des clips). nil si aucun projet, aucune plage, ou
// une plage vide. Coût mémoire : une copie de l'arbre par gel (les chaînes sont partagées) — le
// journal [PERF] « export : gel » le dit.
//
// Un gel vit jusqu'à `releaseExportSnapshot:` / `releaseAllExportSnapshots` : changer de projet ou
// d'onglet ne le libère PAS, et un lot de plages rend plusieurs fois le même gel.
- (NSString* _Nullable)freezeExportSnapshotForRanges:(NSArray<NSArray<NSNumber*>*>* _Nonnull)ranges;
- (void)releaseExportSnapshot:(NSString* _Nonnull)snapshotID;
- (void)releaseAllExportSnapshots;
- (NSInteger)exportSnapshotCount;

// Rend la plage `rangeIndex` d'un gel : un clone FRAIS de l'arbre figé (jamais un clone déjà rendu),
// puis le rendu ordinaire sur copie (mêmes réglages que `exportMixToFileAsync:…onEditCopy:YES`).
// Ne lit JAMAIS l'Edit vivant. `start`/`end` sont la fenêtre écrite (celle de la plage gelée en
// pratique). Un identifiant inconnu (libéré, jamais gelé) ou une plage hors bornes fait échouer le
// completion avec un message ; un export déjà en cours aussi. Même contrat de completion que
// l'appel ci-dessus (main thread).
- (void)exportMixToFileAsync:(NSString* _Nonnull)filePath
                fromSnapshot:(NSString* _Nonnull)snapshotID
                  rangeIndex:(NSInteger)rangeIndex
                       start:(double)startSecs
                         end:(double)endSecs
                  sampleRate:(double)sampleRate
                    bitDepth:(NSInteger)bitDepth
                   dithering:(BOOL)dithering
                  completion:(void(^)(BOOL ok, NSString* _Nullable errorMessage))completion
                  NS_SWIFT_UI_ACTOR;

// Crête (valeur absolue maximale, linéaire : 1.0 = 0 dBFS) du signal envoyé à l'écrivain par le
// dernier rendu de piste FLAC vers `filePath`, avant quantification — nil si ce rendu n'a pas été
// mesuré (destination non FLAC, rendu échoué). Lecture UNIQUE : la valeur est retirée. Au-delà de
// 1.0, le fichier FLAC est écrêté (FLAC est entier) ; c'est à l'appelant de le signaler.
- (NSNumber* _Nullable)takeRenderPeakForFilePath:(NSString* _Nonnull)filePath;

// Avancement de l'export en cours (0…1), 0 si aucun. À poller pour une barre de progression.
- (float)exportProgress;

// YES tant qu'un export est en cours (rendu lancé, completion pas encore appelée).
- (BOOL)isExporting;

// Demande l'arrêt de l'export en cours. Le completion sera appelé avec ok=NO et le message
// « Cancelled » ; le fichier partiellement écrit est à effacer par l'appelant.
- (void)cancelExport;

// CRÊTES DU RENDU EN COURS — de quoi dessiner la waveform pendant qu'elle se fabrique.
//
// Tracktion offre déjà l'accroche : EditRenderer::render prend un IncomingDataReceiver et lui
// passe CHAQUE bloc rendu, après dithering et juste avant l'écriture. On voit donc exactement ce
// qui part sur le disque, sans patch de moteur et sans relire le fichier.
//
// La résolution est FIXE (`exportPeakResolution` seaux pour tout le rendu, quelle qu'en soit la
// durée) : la mémoire ne dépend pas de la longueur, et la waveform pousse de gauche à droite sur
// une largeur connue d'avance — ce qui est précisément ce qu'on montre.
//
// `exportPeaks` rend des `float` par paires (min, max), UNIQUEMENT pour les seaux déjà remplis :
// la longueur de la donnée dit donc jusqu'où le rendu est allé. Les crêtes du dernier export
// SURVIVENT à sa fin (c'est le lancement du suivant qui les efface), pour que la fenêtre garde
// sous les yeux ce qu'elle vient de produire.
+ (NSInteger)exportPeakResolution;
- (NSData* _Nullable)exportPeaks;

// SONIE DU RENDU EN COURS (ITU-R BS.1770-4 / EBU R128), mesurée sur la même accroche que les
// crêtes : chaque bloc rendu passe dans Shared/OBJLoudness.h (pondération K recalculée pour la
// fréquence de rendu, true peak 4×) qui le découpe en SOUS-BLOCS de 100 ms.
//
// `exportLoudnessBlocksFrom:` rend les sous-blocs d'indice `from` et suivants, jusqu'au dernier
// COMPLET, sous la forme de paires de `double` (énergie pondérée moyenne du sous-bloc, true peak
// linéaire) — 16 octets par 100 ms. La lecture est donc INCRÉMENTALE : l'appelant garde le nombre
// de sous-blocs déjà reçus et le repasse. Les fenêtres (400 ms, 3 s), les portes et la plage de
// sonie sont de l'arithmétique sur cette série : Export/LoudnessAnalysis.swift.
//
// Vide tant que le rendu n'a rien mesuré ; nil si aucun export n'a jamais été lancé. Comme les
// crêtes, la série du dernier export SURVIT à sa fin (le lancement du suivant la remplace).
- (NSData* _Nullable)exportLoudnessBlocksFrom:(NSInteger)from;

// Plugins VST3/AU — rack par objet sonore
// availablePlugins : liste des plugins connus (scan préalable ou cache)
// Chaque dict : @{@"name":…, @"manufacturer":…, @"identifier":…, @"format":…}
- (NSArray<NSDictionary*>*)availablePlugins;
// ARA (docs/ara_melodyne_plan.md, étape 1) : chaque entrée de availablePlugins porte `isARA` (VST3 seulement :
// moduleinfo.json, ou chaîne « ARA Main Factory » de l'exécutable — aucun binaire chargé). Un AU n'est
// JAMAIS une source ARA (Q2). Pour POSER une source ARA, la description doit être résolue : le module VST3
// est chargé pour lire le vrai hasARAExtension. Renvoie {identifier, format:"VST3", name, manufacturer},
// ou nil (pas un VST3 ARA).
- (NSDictionary* _Nullable)resolveARAPluginInfo:(NSDictionary* _Nonnull)pluginInfo;
// Idem, et `definitive` (facultatif) dit si un nil est un VERDICT (module chargé, sans ARA) ou un « pas pu juger ».
- (NSDictionary* _Nullable)resolveARAPluginInfo:(NSDictionary* _Nonnull)pluginInfo definitive:(BOOL* _Nullable)definitive;
// MARK: ARA — source Melodyne (étape 3 ; docs/ara_melodyne_plan.md §2)
//
// Pose une source ARA sur un objet AUDIO. nil = succès ; sinon la RAISON (machine, anglais) :
// no_edit, not_an_audio_clip, already_ara, source_file_missing, speed_not_one, reversed, looping,
// not_ara_plugin, ara_setup_failed. Échec ⇒ le clip reste en lecture fichier : l'objet sonne SEC,
// il ne devient jamais muet. `archive` : nil ou {data (base64), sourceID, modID, docArchiveID}.
- (NSString* _Nullable)setARASource:(NSDictionary* _Nonnull)pluginInfo
                            archive:(NSDictionary* _Nullable)archive
                        forObjectID:(NSString* _Nonnull)uuid NS_SWIFT_NAME(setARASource(_:archive:forObjectID:));
- (void)removeARASourceForObjectID:(NSString* _Nonnull)uuid;
// {data, sourceID, modID, docArchiveID, bytes, ms} ; nil si pas de source ARA active. Efface « périmée ».
- (NSDictionary* _Nullable)captureARAArchiveForObjectID:(NSString* _Nonnull)uuid;
// Une retouche (ou la fin d'une analyse) est arrivée depuis la dernière capture.
- (BOOL)isARAArchiveStaleForObjectID:(NSString* _Nonnull)uuid;
#if DEBUG
- (void)debugMarkARAStale:(NSArray<NSString*>* _Nonnull)objectIDs;
#endif
// {valid, analysing, regions, mode ("ara"|"disabled"|"none"), plugin}
- (NSDictionary<NSString*, id>* _Nonnull)araStatusForObjectID:(NSString* _Nonnull)uuid;
// Les notes que Melodyne a analysées : [{pitch, start, duration, velocity}] (secondes du contenu).
- (NSArray<NSDictionary*>* _Nonnull)araAnalysedNotesForObjectID:(NSString* _Nonnull)uuid;
// L'éditeur natif de la source ; `sourceKey` = clé de fenêtre (pas un plugin de pluginMap).
- (void)openARAEditorForObjectID:(NSString* _Nonnull)uuid sourceKey:(NSString* _Nonnull)key colorHex:(NSInteger)colorHex;
- (void)closeARAEditorForObjectID:(NSString* _Nonnull)uuid;
// La vue des éditeurs ouverts suit ces objets (le dernier de la liste l'emporte).
- (void)notifyARASelection:(NSArray<NSString*>* _Nonnull)objectIDs;
// Une retouche ou une fin d'analyse est arrivée sur l'objet (thread principal).
@property (nonatomic, copy, nullable) void (^onARAContentChanged)(NSString * _Nonnull objectID);
// Requête de transport d'un plugin ARA (kind : 0 start, 1 stop, 2 setPosition(a=s), 3 setCycleRange(a=début,
// b=durée), 4 enableCycle(a=0/1)). Posé ⇒ l'hôte traite la requête ; non posé ⇒ comportement natif.
@property (nonatomic, copy, nullable) void (^onARATransportRequest)(NSInteger kind, double a, double b);
// DEBUG (debug.ara_probe) : {has_ara, resolved_identifier, resolved_format, resolved_name,
// factory_archive_id, factory_plugin_name, api_generation_lowest/highest, supports_timestretch}.
- (NSDictionary<NSString*, id>* _Nonnull)debugARAProbe:(NSDictionary* _Nonnull)pluginInfo;

// hasCachedPlugins : YES si un cache UserDefaults existe (evite un scan au démarrage)
- (BOOL)hasCachedPlugins;

// scanPlugins : scan async VST3+AU, appelle completion sur le main thread avec la liste
// Sauvegarde automatiquement le résultat dans UserDefaults.
- (void)scanPluginsWithCompletion:(void(^)(NSArray<NSDictionary*>*))completion;
// The same, telling on the main thread the plugin being read and the count (I-SYS-27).
- (void)scanPluginsWithProgress:(void(^_Nullable)(NSString* _Nonnull name, NSInteger done, NSInteger total))progress
                     completion:(void(^_Nonnull)(NSArray<NSDictionary*>* _Nonnull))completion;

// clearPluginCache : supprime le cache UserDefaults (force un nouveau scan au prochain lancement)
- (void)clearPluginCache;

// addPlugin:toObjectID : insère le plugin dans le rack de l'objet.
// Retourne un identifiant d'instance (pluginKey) ou nil si échec.
- (NSString* _Nullable)addPlugin:(NSDictionary*)pluginInfo toObjectID:(NSString*)uuid;

// addPlugin:toObjectID:stateXML : variante avec restauration d'état.
// Si stateXML est non nil et représente un ValueTree "PLUGIN" valide, le plugin est
// recréé directement depuis cet arbre (round-trip Tracktion : params built-in +
// state binaire externe restaurés). Sinon, comportement identique à addPlugin:toObjectID:.
- (NSString* _Nullable)addPlugin:(NSDictionary*)pluginInfo
                      toObjectID:(NSString*)uuid
                        stateXML:(NSString* _Nullable)stateXML;

// getPluginStateXML : état complet du plugin sérialisé en XML (params built-in +
// state binaire externe), ou nil si le plugin est introuvable. À sauvegarder dans
// le projet et à repasser à addPlugin:toObjectID:stateXML: à l'ouverture.
- (NSString* _Nullable)getPluginStateXML:(NSString*)pluginKey;
// The same state, for the UNDO snapshot only: answered from a per-plugin cache unless the plugin
// may have changed since it was last read (a parameter moved, its tree moved, its editor is or was
// open, the engine rewrote its state). Save, copy and consolidation keep the full read above.
- (NSString* _Nullable)getPluginStateXMLForUndo:(NSString*)pluginKey NS_SWIFT_NAME(getPluginStateXMLForUndo(_:));
@property (nonatomic) BOOL stateCacheEnabled;
@property (nonatomic, readonly) int stateCacheHits;
@property (nonatomic, readonly) int stateCacheMisses;
- (void)resetStateCacheCounters;

// A plugin's OWN programs (its factory presets) — an external instance only, loaded; [] for a
// built-in, an instance still loading, or a plugin with no programs. `setPluginProgram:` lays one
// (NO if out of range or not loaded); the state it lays is the instance's from then on.
- (NSArray<NSString*>*)pluginProgramNames:(NSString*)pluginKey;
- (int)pluginCurrentProgram:(NSString*)pluginKey;
- (BOOL)setPluginProgram:(NSString*)pluginKey index:(int)index;

// The trims around a plugin, in dB (engine patch 0045): an input gain before it, an output gain after
// it, then the compensation (the gain match's) after that; ramped over one block, applied live and in
// renders, bypassed with the plugin.
- (void)setPluginTrims:(NSString*)pluginKey inputDb:(double)inputDb outputDb:(double)outputDb
        compensationDb:(double)compensationDb;
// Switches the K-weighted measurement of a plugin's input and output on or off (the gain match).
- (void)setPluginLoudnessMeasuring:(NSString*)pluginKey enabled:(BOOL)enabled;
// {blocks, total, input_lufs, output_lufs} over the last `seconds` (gated at -70 LUFS); nil = never measured.
- (NSDictionary<NSString*, NSNumber*>* _Nullable)pluginLoudnessReading:(NSString*)pluginKey seconds:(double)seconds;
// Reads the plugin's OWN bypass parameter (a VST3's kIsBypass, an AU's BypassEffect; NO for a plugin
// without one) and tells the measurement: while it is on, nothing is measured. Polled by the editor bar.
- (BOOL)refreshProbeBypass:(NSString*)pluginKey;
// INPUT WATCH (diagnostic): what really arrives at an external plugin, live (@see OBJProbeState::watchingInput).
// Switching it on resets the reading. The reading: {blocks, channels_min, channels_max, peak_l, peak_r,
// max_diff}; nil = never watched.
- (void)setPluginInputWatch:(NSString*)pluginKey enabled:(BOOL)enabled;
- (NSDictionary<NSString*, NSNumber*>* _Nullable)pluginInputWatchReading:(NSString*)pluginKey;

// applyPluginStateXML:forPlugin: — ré-applique un état à l'instance VIVANTE, sans la détruire
// ni la recharger. C'est la contrepartie de getPluginStateXML: pour une annulation, et ce que
// `restorePluginStateFromValueTree` sait faire depuis toujours (le timer de ré-affirmation s'en
// sert déjà après chaque chargement). NO si le plugin est introuvable, si l'XML n'est pas un
// arbre PLUGIN, ou si son format ne sait pas se faire ré-appliquer un état.
// Ne touche NI les enfants de l'arbre vivant (donc pas ses courbes d'automation, que le modèle
// repousse de son côté) NI l'identité du plugin.
- (BOOL)applyPluginStateXML:(NSString*)stateXML forPlugin:(NSString*)pluginKey;

// Idem, adressé par (plugin, hôte) : ne fait rien quand la clé appartient à la chaîne d'un AUTRE hôte
// (id de plugin dupliqué dans un projet ouvert sans réparation — @see foreignPluginKeyRefusals). C'est
// la porte de l'annulation d'un objet ou d'un bus ; celle de dessus, par clé seule, reste ambiguë.
- (BOOL)applyPluginStateXML:(NSString * _Nonnull)stateXML
                  forPlugin:(NSString * _Nonnull)pluginKey
                forObjectID:(NSString * _Nonnull)uuid;

// removePlugin:fromObjectID : retire le plugin (par pluginKey = ObjectPlugin.id.uuidString)
- (void)removePlugin:(NSString*)pluginKey fromObjectID:(NSString*)uuid;

// setPlugin:enabled:forObjectID : bypass/unbypass
- (void)setPlugin:(NSString*)pluginKey enabled:(BOOL)enabled forObjectID:(NSString*)uuid;

// movePlugin:toIndex:forObjectID : réordonne le plugin dans la chaîne.
// toIndex = index final dans le tableau modifié (après retrait de la position source).
- (void)movePlugin:(NSString*)pluginKey toIndex:(int)toIndex forObjectID:(NSString*)uuid;

// Diagnostic : log tous les AU/VST3 trouvés (dossiers + scan JUCE) dans la console Xcode
- (void)diagnosticScanPlugins;

// ÉTAPE 2 — compilateur déclaratif : (re)construit en UN SEUL RackType toute la chaîne FX
// user de l'objet à partir de l'arbre passé (source de vérité = modèle Swift). Réconcilie
// les Plugin::Ptr par id (réutilise/crée/retire), puis reconstruit toutes les connexions.
// Chaque entrée de `tree` :
//   feuille : @{@"id":…, @"kind":@"plugin", @"identifier":…, @"format":…, @"name":…,
//              @"stateXML":… (optionnel), @"enabled":@(BOOL)}
//   bloc // : @{@"kind":@"rack", @"voices":@[ @[<entrées série>], … ]}
//   bac FX  : @{@"id":…, @"kind":@"fxlink", @"plugins":@[<feuilles>]} — déplié en ses feuilles
//              (l'on/off commun du bac est déjà replié dans chaque feuille côté Swift ; sa sortie
//              est un étage de gain, une feuille comme une autre — format 25)
// `sendChains` : les plugins que PORTE chaque envoi de l'objet — @[ @{@"aux":…, @"plugins":@[<feuilles>]} ]
// (INC 3) ; compilés dans la liste propre du plugin d'envoi, posé désactivé si le pont ne l'a pas
// encore posé. @[] = aucun envoi ne porte de plugin.
// Retourne la liste des pluginKeys NON RÉSOLUS (introuvables) — le caller les retire du modèle.
- (NSArray<NSString*>*)compileUserRackForObjectID:(NSString*)uuid
                                             tree:(NSArray<NSDictionary*>*)tree
                                       sendChains:(NSArray<NSDictionary*>* _Nonnull)sendChains;

// Niveau audio mesuré (0..1) à la sortie d'un plugin du rack (vu-mètre par carte synoptique).
- (float)audioLevelForPluginKey:(NSString*)pluginKey forObjectID:(NSString*)uuid;

// VU par plugin, sans nœud de graphe (patch moteur 0042) : le plugin mesure lui-même sa SORTIE (RMS).
// `owner` = identifiant de la vue qui s'enregistre ; `keys` = TOUTES les clés qu'elle affiche (liste
// vide = désenregistrement). Ce qui est mesuré = l'union des propriétaires. Une clé non enregistrée,
// un plugin désactivé/bypassé, un transport arrêté ou un export en cours lisent 0.
- (void)setMeteredPluginKeys:(NSArray<NSString*>*)keys forOwner:(NSString*)owner;

// Gain dB d'une voie parallèle (ObjGain de fin de voie), ajusté à chaud (sans recompiler).
- (void)setVoiceGain:(float)dB forBlockID:(NSString*)blockID voiceIndex:(int)vi objectID:(NSString*)uuid;

// Paramètres AUTOMATABLES d'un plugin — built-in Tracktion comme AU/VST : c'est
// `getAutomatableParameters()` qui répond, et il vaut pour les deux familles. L'ordre du tableau
// EST l'index attendu par `setPluginParam:index:`.
//
// Deux pièges pour l'appelant :
//  • un plugin EXTERNE dont l'instance n'est pas encore chargée (chargement asynchrone) répond une
//    liste VIDE — ce n'est pas « ce plugin n'a pas de paramètres », c'est « pas encore » ; ne pas
//    mettre ce résultat en cache (@see pluginInstanceState:) ;
//  • `minValue`/`maxValue` sont dans l'UNITÉ RÉELLE du paramètre. Les externes sont normalisés
//    0…1 par Tracktion, mais un built-in ne l'est PAS (une fréquence va de 30 à 18000). Toute
//    valeur poussée est bornée sur cette plage côté moteur.
// Chaque dict : @{@"name":…, @"paramID":…, @"value":@float, @"minValue":@float, @"maxValue":@float, @"valueAsString":…,
// @"defaultValue":@float ou NSNull}
- (NSArray<NSDictionary*>*)getPluginParams:(NSString*)pluginKey;
- (void)setPluginParam:(NSString*)pluginKey index:(int)index value:(float)value;
// La valeur COURANTE d'un seul paramètre (unité réelle du paramètre, la même que `getPluginParams:`), sans
// construire le tableau de tous les autres — la lecture d'un contrôleur MIDI qui bouge (reprise graduée, INC 3
// du mapping) ne peut pas payer `valueAsString` de chaque paramètre à chaque CC. NAN si le plugin ou l'index
// est inconnu (instance externe pas encore chargée comprise).
- (float)pluginParamValue:(NSString*)pluginKey index:(int)index;

// MARK: - Automations — courbes de paramètre
//
// Une courbe se pousse ENTIÈREMENT, jamais point par point : le modèle Swift fait foi et
// l'appel REMPLACE ce que le moteur porte. Une liste vide efface donc la courbe, et le
// paramètre reprend de lui-même sa valeur statique (celle du dernier setGainDb/setLevelDb) —
// c'est ainsi qu'on retire une automation, et ainsi qu'on neutralise celle d'un objet réduit au
// silence par un mute/solo, dont le fader doit rester au -96 poussé par updateVolume:.
//
// TEMPS EN SECONDES DE L'EDIT, pas relatif à l'objet : la conversion se fait côté Swift, seul
// endroit où vit le début de l'objet. Elle vaut aussi pour un objet DANS un groupe — le
// ContainerClip d'un groupe porte un offset égal à son début, donc temps local = temps edit
// (@see refreshContainerSpanForKey:), et cela reste vrai à deux niveaux d'imbrication. Corollaire
// à ne pas oublier côté appelant : tout déplacement ou rognage de l'objet impose un nouveau push.
//
// Chaque point : @{@"t":@double (secondes edit), @"v":@float (unité du paramètre),
//                  @"c":@float (courbure du segment sortant, -1…+1)}. Les points doivent être
// TRIÉS par temps croissant.
//
// Pousser une courbe ne reconstruit PAS le graphe audio : c'est une édition de ValueTree, dont
// le moteur ne tire qu'un recalcul différé (10 ms) de l'itérateur d'automation du paramètre.
typedef NS_ENUM(NSInteger, OBJAutomationTarget) {
    OBJAutomationTargetVolume = 0,  // fader ObjGain de l'objet, paramètre « gain » (dB)
    OBJAutomationTargetPan,         // fader ObjGain de l'objet, paramètre « pan » (-1…+1)
    OBJAutomationTargetSend,        // ObjAuxSend vers `targetKey` (= auxID), « level » (dB)
    OBJAutomationTargetPlugin,      // plugin user `targetKey`, paramètre `paramID`
};

// Silencieux si la cible n'existe pas côté moteur (objet dont le rack n'a jamais été compilé,
// envoi non câblé, plugin retiré) : le modèle fait foi et repoussera quand elle existera.
- (void)setAutomationCurve:(NSArray<NSDictionary*>*)points
                 forObject:(NSString*)uuid
                    target:(OBJAutomationTarget)target
                 targetKey:(NSString* _Nullable)targetKey
                   paramID:(NSString* _Nullable)paramID;

// MARK: Contrôleur > automation (docs/plan_midi_mapping.md 2.9, INC 4)
//
// Quand un contrôleur MIDI touche un paramètre automatisé, il l'emporte sur la courbe jusqu'au prochain DÉPART de la
// lecture. Le moteur n'a rien de plus à faire que lever le drapeau `bypass` de la courbe de Tracktion (un atomique lu
// par `isEnabledAt`) : le paramètre garde alors sa valeur EXPLICITE — celle que l'écriture du contrôleur vient de poser
// par le setter ordinaire — en lecture comme à l'arrêt. Aucun patch moteur.
//
// Un état de SESSION : jamais dans le modèle, jamais dans un instantané d'annulation, jamais dans un rendu (les copies
// de rendu — export, cuisson, consolidation — le retirent de leur arbre). Le moteur retient l'adresse de ce qu'il tient,
// car le drapeau ne survit pas à une recompilation de chaîne (un NOUVEAU paramètre) : chaque `setAutomationCurve:` le
// repose sur le paramètre d'aujourd'hui.
//
// Silencieux si la cible n'existe pas côté moteur (comme `setAutomationCurve:`).
- (void)setAutomationOverride:(BOOL)on
                    forObject:(NSString*)uuid
                       target:(OBJAutomationTarget)target
                    targetKey:(NSString* _Nullable)targetKey
                      paramID:(NSString* _Nullable)paramID;
// Tous les contrôleurs lâchent : les courbes reprennent la main. Appelé au départ de la lecture et au chargement.
- (void)clearAutomationOverrides;
// Combien de paramètres le moteur tient aujourd'hui (test).
- (NSInteger)automationOverrideCount;
// Ce que le MOTEUR sait d'un paramètre : {value: valeur courante dans l'unité du paramètre, bypassed: BOOL, points: int}.
// nil si le paramètre n'existe pas côté moteur. Lecture de débogage (`mapping.debug.param_value`).
- (NSDictionary<NSString*, NSNumber*>* _Nullable)automationParamProbeForObject:(NSString*)uuid
                                                                        target:(OBJAutomationTarget)target
                                                                     targetKey:(NSString* _Nullable)targetKey
                                                                       paramID:(NSString* _Nullable)paramID;

// LINK d'instances de plugin : associe pluginKey à un groupe (groupID). Tant que ≥2
// plugins partagent un groupID, toute modif d'un paramètre automatable de l'un FAITE PAR UNE MAIN
// — un geste sur l'instance, une écriture de l'hôte (setPluginParam:), ou tant que son éditeur natif
// est ouvert — est répercutée sur les autres (matching par index — instances du MÊME plugin). Ce que
// l'instance annonce d'elle-même (état reposé, programme, liste de paramètres reconstruite,
// automation qui la pilote) ne l'est pas : cela décrit CETTE instance. Idempotent.
// Doit être (ré)appelé après (re)création des instances (ex. chargement de projet).
- (void)setPluginLinkGroup:(NSString*)pluginKey groupID:(NSString*)groupID;
// Le membre dont l'état fait foi pour la DÉFINITION du groupe : celui qui a porté la dernière
// modification réelle (rediffusée par le mirror, poussée par la synchro d'état, ou désignée par
// resyncLinkedStateFrom:). nil tant que rien n'a été modifié depuis l'armement : la définition
// enregistrée reste alors la référence — jamais « le premier membre rencontré ».
- (NSString * _Nullable)linkGroupAuthority:(NSString * _Nonnull)groupID;
// Détache pluginKey de son groupe (retire les listeners). À appeler avant destruction.
- (void)clearPluginLinkGroup:(NSString*)pluginKey;

// SYNCHRO D'ÉTAT AU REPOS des instances d'un groupe lié. Le link de paramètres ne porte que ce
// que le plugin publie à l'hôte ; un plugin comme Pro-Q 4 garde d'autres réglages (le switch
// « Spectral » d'une bande dynamique…) dans son seul chunk d'état. Quand un membre lié change
// de chunk sans que l'hôte l'ait vu — constaté à la fin d'un geste, toutes les 500 ms tant qu'un
// éditeur de groupe est ouvert, à la fermeture de cet éditeur — son chunk est posé sur les autres
// membres du groupe (même modèle de plugin seulement). Rien à appeler pour cela.
//
// flushLinkedStateSync : force la constatation MAINTENANT pour tout ce qui peut avoir bougé (un
// éditeur ouvert sur un membre lié, un geste terminé mais pas encore poussé). À appeler avant de
// lire les états des plugins pour les figer — instantané d'annulation, sauvegarde, copie : sans
// quoi ils fixeraient un groupe encore en désaccord avec lui-même.
- (void)flushLinkedStateSync;
// Rappelé (thread principal) quand un chunk vient d'être posé sur d'autres membres : le projet a
// changé sans qu'aucun geste du modèle ne l'ait dit.
@property (nonatomic, copy, nullable) void (^onLinkedPluginStateSynced)(NSString * _Nonnull sourceKey,
                                                                        NSArray<NSString *> * _Nonnull targetKeys);
// Diagnostic : compteurs de pushes, baselines (taille du chunk), gestes ouverts, instances en
// attente, modèles instables, état du minuteur.
- (NSDictionary * _Nonnull)linkStateDebugInfo;
// How many times the engine refused to reuse, move or act on a plugin key that another host's chain
// holds — a compile, or one of the operations addressed by (plugin key, host): removePlugin, setPlugin,
// movePlugin, setVoiceGain, plugin-parameter automation, applyPluginStateXML:forObjectID: — since
// launch. A duplicated plugin id (a file opened without repairing it) is the only thing that makes
// it climb: 0 in a sound project. Methods addressed by the key alone cannot refuse, and are ambiguous
// on such an id.
- (NSInteger)foreignPluginKeyRefusals;
// Sidechain probe (debug.plugin_buses) — what an instance REALLY exposes, read off the live
// instance: Tracktion's own view (`can_sidechain`, the channel names `getChannelNames` hands the
// graph builder, the sidechain source and its wires) and, for a plugin that wraps a JUCE
// processor (AU/VST3), every input/output bus as JUCE negotiated it (name, channels, enabled,
// enabled by default, main, layout). nil = key unknown. `loaded` NO = an external plugin whose
// instance is still loading: the buses are not known YET, not absent. Reads only, touches nothing.
- (NSDictionary<NSString*, id>* _Nullable)pluginBusesInfo:(NSString* _Nonnull)pluginKey;
// MARK: Channel width of a plugin (mono / mono→stereo / stereo) — the main bus, as the graph reads it.
// Variants: "mono" (1→1), "mono_stereo" (1→2), "stereo" (2→2). nil = key unknown.
//   external   YES for an AU/VST3; NO for a built-in / in-house plugin (no menu, only the counts).
//   loaded     NO = the instance is still loading: nothing else is known YET.
//   inputs / outputs   the main bus's channels (outputs >= 1, as `getNumOutputChannelsGivenInputs`).
//   current    the variant name, or NSNull when the instance is in none of the three.
// With `probe` YES (an external, loaded plugin): `variants` = [{id, inputs, outputs, supported, current}] and
// `exact`. AU: `supported` is exact (JUCE compares with the layouts the unit declared, no initialisation
// needed). VST3: exact while the playback context is NOT allocated; once it is, JUCE answers "yes unless
// discrete" — `exact` NO says so, and a refusal met at application is remembered (supported becomes NO).
// Reads only: touches no state (the VST3 probe, hors contexte actif, essaie puis restaure le layout).
- (NSDictionary<NSString*, id>* _Nullable)pluginChannelInfo:(NSString* _Nonnull)pluginKey
                                              probeVariants:(BOOL)probe;
// Puts an external plugin's main bus in a variant. Main thread; allocates the playback context first (an AU
// refuses state and some bus changes until initialised), captures the state, applies `setBusesLayout`
// (which writes the new `layout` into the plugin's tree), re-asserts the state behind (the existing deferred
// mechanism), re-lays a keyed plugin's sidechain wires and rebuilds the graph. {ok, changed, inputs, outputs,
// current} or {ok: NO, reason}: bad_params, unknown_plugin, foreign_host, not_external, bad_variant, not_loaded,
// recording (the change frees the playback context, which stops playback: while it merely PLAYS, the transport is stopped, the bus changed and playback resumed at the same position — a brief cut — but a recording is never stopped: refused), unsupported,
// refused. The model's `stateXML` is NOT updated here (EditViewModel+ChannelWidth does it, with the undo point).
- (NSDictionary<NSString*, id>* _Nonnull)setChannelLayoutVariant:(NSString* _Nonnull)variant
                                                       forPlugin:(NSString* _Nonnull)pluginKey
                                                     forObjectID:(NSString* _Nullable)hostKey
    NS_SWIFT_NAME(setChannelLayout(variant:forPlugin:forObjectID:));
// MARK: The audio bridge (sidechain) — docs/plan_sidechain.md §5.8. The model decides what is routed
// (EditViewModel+Bridge); these lay it down in ONE transaction per sync, on the main thread:
// beginBridgeSync, the ensure/set calls for every active route, commitBridgeSync (clears what the
// sync did not touch, then ONE restartPlayback if anything the graph reads changed).
- (void)beginBridgeSync;
// An engine-only TAP plugin at the end of `sourceKey`'s chain (an object, or a stem; never the Main),
// post-fader and post-window. `rank`: -1 for an object, the stem's rank for a stem.
- (void)ensureBridgeTapForSource:(NSString* _Nonnull)sourceKey rank:(NSInteger)rank;
// Points a plugin's sidechain input at `sourceKey`'s tap (nil, or a source with no tap, clears it):
// source id, wires (laid later by the latency tick if the plugin is still loading), the built-in
// compressor's trigger flag, and the rank the plugin's reader runs at.
- (void)setSidechainForPlugin:(NSString* _Nonnull)pluginKey source:(NSString* _Nullable)sourceKey rank:(NSInteger)rank NS_SWIFT_NAME(setSidechain(forPlugin:source:rank:));
// The rank of an object's unit: a child or an aux carries it on its clip, any other top-level object
// moves to the pool track of (stem, lane, rank). 0 = no rank.
- (void)setBridgeRank:(NSInteger)rank forID:(NSString* _Nonnull)uuid;
- (void)commitBridgeSync;
// The newest published build, as plain data (plan §4.8): `build`, `taps`, `readers`. nil = none yet.
- (NSDictionary<NSString*, id>* _Nullable)bridgeReport;
// The sender's plugin list as roles, in order ({index, role, key?, aux?, tap_position?, type?,
// segment_start?, segment_end?}); nil if the host is unknown.
- (NSArray<NSDictionary*>* _Nullable)chainLayoutForObjectID:(NSString* _Nonnull)uuid;
// DEBUG: the host's REAL chain, nested (a parallel block carries its branches): {index, role, type, enabled,
// key?, mode? (a pick or a fold half), branches?}; nil if the host is unknown.
- (NSArray<NSDictionary*>* _Nullable)engineChainForObjectID:(NSString* _Nonnull)uuid;
// YES if the LIVE instance can take a sidechain (an AU still loading answers NO: not known yet).
- (BOOL)pluginCanSidechain:(NSString* _Nonnull)pluginKey;
// DEBUG tool: sets a numeric property on a live plugin's state (the latency tester's `time`).
- (BOOL)debugSetPluginProperty:(NSString* _Nonnull)property value:(double)v forPlugin:(NSString* _Nonnull)pluginKey;
// Un tick de la synchro d'état sur UNE instance, à la demande (API de debug) — les clés des
// instances écrasées. `force` NO exige la stabilité, comme le minuteur ; OUI pousse tel quel.
- (NSArray<NSString *> * _Nonnull)debugLinkStateTick:(NSString * _Nonnull)pluginKey force:(BOOL)force;
- (BOOL)isLinkStatePending:(NSString * _Nonnull)pluginKey;
// Répare un groupe déjà en désaccord : le chunk de cette instance fait foi et est posé sur les
// autres membres, sans rien demander à la référence. Les clés des instances écrasées.
- (NSArray<NSString *> * _Nonnull)resyncLinkedStateFrom:(NSString * _Nonnull)pluginKey;
// Le chunk d'état binaire VIVANT de l'instance (base64 standard), nil si absent ou illisible. La lecture
// de `plugin.get_state`, qui compare deux membres sans passer par le modèle.
- (NSString * _Nullable)pluginStateChunkBase64:(NSString * _Nonnull)pluginKey;
// Pose un chunk (base64 standard) sur l'instance vivante SANS synchro ni baseline : un changement d'état
// que rien n'a annoncé, comme celui d'une GUI native. Réservé à l'API de debug.
- (BOOL)debugInjectPluginStateChunk:(NSString * _Nonnull)base64 forPlugin:(NSString * _Nonnull)pluginKey;
// Fait émettre à l'instance vivante la notification « le processeur a changé » que certains AudioUnits
// envoient en retard après un chargement (`kAudioUnitProperty_PresentPreset` → `updateHostDisplay`).
// `paramInfo` NO = « programme changé » seul (le cas réel), OUI = « liste de paramètres changée » aussi.
// Rend déterministe une course autrement aléatoire (cf. patch moteur 0035). Réservé à l'API de debug.
- (BOOL)debugForcePluginProcessorChanged:(NSString * _Nonnull)pluginKey paramInfo:(BOOL)paramInfo;

// Rattache pluginKey à un groupe qu'il avait quitté, en ADOPTANT ses réglages : l'état entier
// (chunk) du membre qui fait autorité — à défaut du premier membre prêt dans l'ordre des clés — est
// posé sur lui (les valeurs de ses paramètres, si l'un des deux ne sait pas lire ou écrire son
// chunk), AVANT que ses propres listeners ne soient armés. Sans cette précaution, le rejoignant pousserait ses réglages sur
// tout le groupe au premier paramètre touché — l'inverse de ce qu'on veut d'un retour.
// Sans membre actif (groupe entièrement détaché), il garde ses réglages et rouvre le groupe.
- (void)relinkPluginAdoptingGroup:(NSString*)pluginKey groupID:(NSString*)groupID;

// Éditeur natif du plugin — ouvre une fenêtre DocumentWindow JUCE.
// Ne fait rien pour les plugins Tracktion built-in (pas d'éditeur natif).
// Si la fenêtre est déjà ouverte, la ramène au premier plan.
// colorHex : couleur d'identité de l'instance (0xRRGGBB, @see ObjectPlugin.colorIndex),
// utilisée pour teinter la barre de titre JUCE et le liseret de la fenêtre.
- (void)openPluginEditor:(NSString*)pluginKey colorHex:(NSInteger)colorHex;

// Une bande que Swift pose SOUS l'UI native d'un éditeur (la bande Sidechain), demandée au moment
// où la fenêtre se crée — l'instance est alors chargée, donc `pluginCanSidechain:` sait répondre.
// Le bloc rend nil pour « pas de bande » ; la vue rendue garde sa hauteur (`frame.size.height`) et
// prend la largeur de l'éditeur. nil = jamais de bande.
- (void)setPluginEditorAccessoryProvider:(NSView* _Nullable (^ _Nullable)(NSString* _Nonnull pluginKey))provider;

// A view Swift lays at the RIGHT of a native editor's title bar (the preset menu), asked for when
// the window is created; its `frame.size.width` is the width it takes. nil = none.
- (void)setPluginEditorTitleAccessoryProvider:(NSView* _Nullable (^ _Nullable)(NSString* _Nonnull pluginKey))provider;

// A view Swift lays just beside the close button of every native editor window, ARA ones included (the padlock);
// its `frame.size` is the size it takes. nil = none.
- (void)setPluginEditorLockViewProvider:(NSView* _Nullable (^ _Nullable)(NSString* _Nonnull pluginKey))provider;

// Where a native editor window REOPENS. Asked once the window exists, with its size in points: return
// YES and fill `origin` (AppKit coordinates, the window frame's origin) to put it there, NO to leave it
// where the engine placed it (centred, cascaded below the editors already open). nil = never asked.
- (void)setPluginEditorPlacementProvider:(BOOL (^ _Nullable)(NSString* _Nonnull pluginKey, NSSize size, NSPoint* _Nonnull origin))provider;

// Told the frame (AppKit coordinates) a native editor window had at the instant it goes away, however
// it goes: its close button, the plugin removed, the editors closed for a tab switch. nil = nobody told.
- (void)setPluginEditorFrameRecorder:(void (^ _Nullable)(NSString* _Nonnull pluginKey, NSRect frame))recorder;

// Ferme l'éditeur natif du plugin (si ouvert).
- (void)closePluginEditor:(NSString*)pluginKey;

// L'éditeur natif du plugin a-t-il une fenêtre ouverte ? Ne dit RIEN des éditeurs built-in,
// qui vivent côté Swift (@see EditViewModel.builtInEditorWindows).
- (BOOL)isPluginEditorOpen:(NSString*)pluginKey;

// La fenêtre AppKit de l'éditeur natif ouvert (nil s'il ne l'est pas) — pour que Swift dispose
// éditeurs natifs et built-in dans UN MÊME placement (@see EditViewModel.EditorTiling).
- (nullable NSWindow*)pluginEditorNSWindow:(NSString*)pluginKey;

// Fait flotter ou non les éditeurs natifs (niveau « toujours au premier plan »).
// Les éditeurs sont flottants par défaut, pour rester visibles au-dessus de la fenêtre
// principale. Il faut pouvoir les redescendre le temps qu'une UI de l'app doive passer devant
// (l'explorateur de plugins) : un popover AppKit reste au niveau normal, il ne peut pas
// franchir le niveau flottant. Le réglage vaut aussi pour les éditeurs ouverts ensuite.
- (void)setPluginEditorsFloating:(BOOL)floating;

// Bascule « masquer / montrer tous les éditeurs » (F tenu + Échap, @see EditViewModel
// `togglePluginEditorsVisibility`). Un éditeur masqué reste OUVERT (isPluginEditorOpen le dit
// toujours) : seule sa fenêtre est retirée de l'écran.
// Les clés des éditeurs natifs (plugin ou ARA) visibles à l'écran, et celles des éditeurs ouverts, même masqués.
// L'app y retire les fenêtres verrouillées avant de masquer ou de fermer.
- (NSArray<NSString*>* _Nonnull)visiblePluginEditorKeys;
- (NSArray<NSString*>* _Nonnull)openPluginEditorKeys;
// Masque ces éditeurs-là.
- (void)hidePluginEditors:(NSArray<NSString*>* _Nonnull)keys;
// Ré-affiche ceux de ces éditeurs qui sont encore ouverts, sans leur donner le focus clavier.
- (void)showPluginEditors:(NSArray<NSString*>* _Nonnull)keys;

// YES quand le focus clavier est dans un champ de SAISIE DE TEXTE d'une fenêtre de plugin.
// Il y a deux familles d'éditeurs, donc deux détections — celle-ci ne couvre que la seconde :
//  - vue Cocoa native (AU d'Apple, plugins non-JUCE) : le premier répondant est un NSTextView
//    (un NSTextField passe par son field editor), ce que le monitor clavier voit tout seul ;
//  - GUI JUCE (la plupart des VST3/AU) : toute la fenêtre est UNE NSView, rien de natif n'a le
//    focus — seul JUCE sait quel composant le détient. D'où cette question posée au moteur.
// Sert au monitor clavier de la timeline : pendant une frappe de texte, les lettres appartiennent
// au plugin, pas aux raccourcis d'outils.
- (BOOL)isEditingTextInPluginEditor;

// YES si le focus clavier est dans une fenêtre d'ÉDITEUR DE PLUGIN (quelle qu'elle soit).
//
// Les deux détections ci-dessus sont impuissantes devant une GUI qui traite `keyDown:` elle-même
// dans une NSView opaque, sans champ AppKit ni JUCE à interroger : les UADX, par exemple. Aucun
// hôte ne sait deviner qu'une telle GUI édite du texte — pas plus Ableton que nous. Ce qu'ils
// font, et ce qu'on fait désormais : quand une fenêtre de plugin a le focus, on la laisse servir
// la touche EN PREMIER, et on ne récupère que ce qu'elle n'a pas consommé (@see
// setPluginKeyFallback:). Une saisie dans le plugin ne peut alors plus déclencher un outil.
- (BOOL)isPluginEditorWindowKey;

// Bout de chaîne des fenêtres d'éditeur : appelé pour toute touche qu'une fenêtre de plugin a
// laissée remonter sans la consommer (la GUI native décline, l'événement remonte la chaîne des
// répondants jusqu'à la fenêtre JUCE, qui nous le passe). Le bloc rend YES s'il l'a traitée.
// C'est ce qui rend R/T/V/P/E et Suppr à la timeline pendant qu'un éditeur a le focus.
- (void)setPluginKeyFallback:(BOOL (^ _Nullable)(NSEvent* _Nonnull))handler;

// Notifié quand une fenêtre d'éditeur NATIVE (VST/AU) s'ouvre (isOpen=YES) ou se ferme
// (isOpen=NO, y compris via son bouton de fermeture). pluginKey = ObjectPlugin.id.uuidString.
// Les éditeurs built-in (sheet SwiftUI) ne passent PAS par ici — gérés côté Swift.
@property (nonatomic, copy, nullable) void (^onEditorVisibilityChanged)(NSString * _Nonnull pluginKey, BOOL isOpen);

// Retourne YES si le plugin a un éditeur natif disponible (ExternalPlugin + hasEditor).
- (BOOL)pluginHasEditor:(NSString*)pluginKey;

// MARK: - Écoute des paramètres (objet consolidé OUVERT, re-miroir vivant)
//
// Tant qu'un objet consolidé est ouvert, on veut reposer ses miroirs dès que l'utilisateur touche
// un FX du contenu édité — y compris les mouvements de knob LIVE dans un éditeur natif/built-in,
// qui ne passent PAS par le modèle Swift. `beginConsolidateEditParamWatch:` installe un écouteur
// sur tous les params automatables des plugins USER des objets `objectKeys` (exemplaire
// matérialisé + descendants) ; chaque changement de valeur appelle
// `onConsolidateEditParamChanged` sur le main thread. Les plugins système (ObjGain/ObjWindowFade/VU)
// sont ignorés — leurs params ne représentent pas une modif de contenu (et le VU spammerait).
@property (nonatomic, copy, nullable) void (^onConsolidateEditParamChanged)(void);
- (void)beginConsolidateEditParamWatch:(NSArray<NSString*>*)objectKeys;
- (void)endConsolidateEditParamWatch;
// Pousse l'état courant des plugins surveillés dans leur ValueTree (chunk externe inclus) : à
// appeler juste avant de reposer un miroir ou de baker, pour que la lecture du sous-arbre capture
// les réglages LIVE des plugins externes (dont le state n'est pas synchronisé en continu).
- (void)flushConsolidateEditPluginStates;

// MARK: - Dernier paramètre TOUCHÉ (éditeur de plugin ouvert)
//
// Sert à la ligne de « future automation » : la bande d'automation d'un objet propose le dernier
// paramètre qu'on a réglé sur lui. Les paramètres pilotés par le modèle Swift (fader, pan,
// envois) se captent côté Swift ; les paramètres d'un plugin, non — un knob tourné dans une GUI
// native AU/VST ne traverse jamais le pont.
//
// PORTÉE VOLONTAIREMENT MINUSCULE, et suffisante : on ne peut toucher un paramètre de plugin que
// par un éditeur OUVERT. On n'écoute donc que les plugins dont l'éditeur est à l'écran — zéro à
// trois à un instant donné — au lieu de poser un écouteur par paramètre de chaque plugin de la
// session (un AU en a des centaines ; c'est exactement le coût que `beginConsolidateEditParamWatch:`
// s'est refusé). Un plugin sans éditeur ouvert ne peut être touché QUE par le modèle Swift, qui
// sait déjà ce qu'il fait.
//
// Le watch RETIENT le plugin (`Plugin::Ptr`) : ses paramètres restent donc valides même si le
// plugin quitte la chaîne pendant que sa fenêtre vit encore. Appeler `end` reste la règle — c'est
// ce qui rend le plugin ET retire les écouteurs.
//
// « Toucher » = SAISIR, pas dérégler. Deux signaux, et le premier compte le plus : le geste de
// prise (`parameterChangeGestureBegin`, qu'une GUI native émet dès qu'on attrape un knob, avant
// tout mouvement) et le changement de valeur. Attraper un paramètre sans le bouger suffit donc à
// le désigner — sans quoi il faudrait dérégler ce qu'on veut automatiser pour pouvoir l'automatiser.
//
// Les changements dus à la LECTURE d'une courbe sont ignorés (un paramètre déjà automatisé a déjà
// sa ligne : le proposer n'aurait aucun sens, et il se re-signalerait à chaque bloc audio).
//
// La VALEUR accompagne la touche, NORMALISÉE 0…1 sur la plage annoncée du paramètre (même
// convention linéaire que `getPluginParams:` / `setPluginParam:`) : le moteur l'a sous la main à
// cet instant précis, et la redemander plus tard coûterait une requête par image de rendu.
@property (nonatomic, copy, nullable) void (^onPluginParamTouched)(NSString * _Nonnull pluginKey,
                                                                   NSString * _Nonnull paramID,
                                                                   float value01);
- (void)beginPluginParamTouchWatch:(NSString*)pluginKey;

// What a hand does in the window of an EXTERNAL plugin, as the plugin says it: 0 a gesture begins, 1 it ends, 2 a value moved,
// 3 its state changed (a preset). `parameter` is the plugin's own index, -1 when there is none. Main thread, and `0` before the
// value has moved. Same life as the watch above. @see OBJPluginHand.h, EditViewModel+PluginHand.
@property (nonatomic, copy, nullable) void (^onPluginHand)(NSString * _Nonnull pluginKey, NSInteger event, NSInteger parameter);
// Before its state is read: the plugin hears the values its window has just set, even if nothing plays it. @see objhand::hear
- (BOOL)hearPluginValues:(NSString* _Nonnull)pluginKey;
// DEBUG: does at the plugin what its window would: "begin", "set" (0…1), "end", "state".
- (BOOL)debugPluginHand:(NSString* _Nonnull)action parameter:(NSInteger)parameter value:(float)value forPlugin:(NSString* _Nonnull)pluginKey;
- (void)endPluginParamTouchWatch:(NSString*)pluginKey;

// État de chargement d'un plugin externe :
//   0 = inconnu (clé absente de _pluginMap)
//   1 = en cours de chargement (instance audio pas encore prête)
//   2 = prêt (instance audio active, ou plugin built-in)
//   3 = erreur (loadError non vide)
- (int)pluginInstanceState:(NSString*)pluginKey;

// Message d'erreur de chargement Tracktion (nil si absent ou aucun).
- (NSString* _Nullable)pluginLoadError:(NSString*)pluginKey;

// Diagnostic dlopen d'un bundle VST3 : vérifie existence, architecture, et charge le binaire
// directement pour obtenir l'erreur précise. Résultats dans la console Xcode.
- (void)diagnosVST3Load:(NSString*)bundlePath;

// Diagnostic complet pour un plugin AU ou VST3 :
//   Q1 — Le format est-il enregistré dans le PluginFormatManager ?
//   Q2 — findAllTypesForFile retourne-t-il des types valides ?
//   Q3 — Quel ValueTree ExternalPlugin::create produit-il ?
//   Q4 — PluginFormatManager::createPluginInstance réussit-il directement ?
- (void)diagnosePlugin:(NSString*)identifier format:(NSString*)format name:(NSString*)name;

// Transport
- (void)play;
- (void)stop;
- (void)seekTo:(double)seconds;
- (double)currentPlaybackPosition;
- (BOOL)isCurrentlyPlaying;

// Chargement de projet en masse : inhibe la réallocation du graphe de lecture (te::TransportControl::
// ReallocationInhibitor) et suspend le veilleur de latence pendant toute la durée du chargement, pour
// que les dizaines/centaines de compileUserRackForObjectID: qui suivent n'en déclenchent chacun une
// reconstruction partielle. Appels EMBOÎTABLES en théorie mais utilisés en PAIRE STRICTE (jamais
// imbriqués) par EditViewModel+ProjectLoad ; `endBulkLoad` réaffirme le contexte et relance la
// lecture UNE SEULE FOIS, à la fin. Aucun patch du sous-module Tracktion : ReallocationInhibitor est
// une API publique déjà exposée par tracktion_TransportControl.h.
- (void)beginBulkLoad;
// DIAGNOSTIC (OBJ_AUDIO_PROBE) : rappels audio horodatés + pic + CPU du mix final. NO sans sonde.
// Une coupe PENDANT LA LECTURE, encadrée (emboîtable ; sans effet à l'arrêt). Entre les deux,
// les fenêtres d'objet (ObjWindowFade, un paramètre LIVE) sont retenues : raccourcir la moitié
// gauche la ferait taire tout de suite, alors que la droite n'est pas encore dans le graphe —
// le temps d'instancier ses plugins (~50 ms pour un UADx) plus la reconstruction. `end`
// reconstruit le graphe tout de suite (au lieu des 120 ms de l'amortisseur) puis pose les
// fenêtres : l'objet entier joue jusqu'à la passation.
- (void)beginPlaybackEdit;
- (void)endPlaybackEdit;
- (BOOL)audioProbeReset;
- (void)audioProbeMark:(NSString*)label;
- (BOOL)audioProbeDumpToPath:(NSString*)path;
// Résumé de la sonde (moyenne/p99/max de getCpuUsage, rappels en retard, blocs coupés) PLUS la
// configuration de parallélisme du moteur : clés `threads`/`workgroup` (toujours présentes, même
// sans sonde), clé `probe` absente sans OBJ_AUDIO_PROBE (`probe_installed` = NO). Plan multi-cœur, étape 0.
- (NSDictionary * _Nonnull)audioProbeStats;
// Compteur d'xruns : nombre de rappels audio dont le calcul a dépassé la durée du bloc
// (juce::AudioDeviceManager::getXRunCount, sans aucune sonde ni variable d'environnement). Cumulé
// depuis l'ouverture du device : JUCE le remet à zéro quand le device est rouvert (rate, buffer,
// changement de carte), l'appelant compare donc des écarts sur une même `generation`. ⚠️ Ce n'est
// PAS un détecteur de coupure matérielle : CoreAudio ne remonte rien dans JUCE, seul le dépassement
// de budget du rappel est compté. -1 sans moteur ou sans device ouvert (--no-audio).
- (NSInteger)audioXRunCount;

// MARK: Pont d'horloge vidéo (plan-video §4.2). Main thread seulement.
// `audible` : secondes de timeline AUDIBLES (getAudibleTimelineTime : le bloc en cours moins la latence
// interne du graphe) ; `latency` : latence de sortie de la carte, en secondes, dans UNE seule fonction
// (objVideoOutputLatencySeconds, à revoir au retour de feat/low-latency-monitoring) ; `playing` : le
// transport tourne. L'appelant calcule `audible − latency + décalage A/V`. Aucune écriture dans le moteur.
- (void)videoClockSample:(double * _Nullable)audible latency:(double * _Nullable)latency
                 playing:(BOOL * _Nullable)playing;
// Recensement du parallélisme exploitable (pistes du pool, plugins externes par piste et par
// container racine, profondeur max des containers). Plan multi-cœur, étape 0.
- (NSDictionary * _Nonnull)parallelismCensus;
// DEBUG / tests : l'arbre RÉEL des clips du moteur, lu dans les pistes du pool puis dans chaque
// ContainerClip — pas dans les tables. Une entrée par clip : id (clé objet, "" si inconnue), kind
// (clip / midi / container), parent (id du container hôte, null à la racine), start / end (secondes
// edit, coupe de tête RENDUE : le début vrai du modèle), track (index de piste du pool). Lecture seule.
- (NSArray<NSDictionary*> * _Nonnull)debugEngineLayout;
- (void)endBulkLoad;

// Onglets : les plugins d'un projet démonté ENTRE begin et end partent en consigne au nom de
// l'onglet `tag`, sans échéance, pour être repris vivants au retour (ré-instancier un UADx est
// lent). `expire…` rend l'échéance ordinaire à ce qui n'a pas été repris ; `release…` libère
// tout à la fermeture de l'onglet.
- (void)beginHoldingParkedPluginsForTab:(NSString*)tag;
- (void)endHoldingParkedPlugins;
- (void)expireParkedPluginsForTab:(NSString*)tag;
- (void)releaseParkedPluginsForTab:(NSString*)tag;

// Tempo et signature temporelle
- (double)getTempo;
- (void)setTempo:(double)bpm;                        // remap=YES (compat init)
- (void)setTempo:(double)bpm remap:(BOOL)remap;      // flag explicite
- (double)getClipStartTimeForID:(NSString*)uuid;     // lit position clip dans Tracktion
- (NSInteger)getTimeSigNumerator;
- (NSInteger)getTimeSigDenominator;
- (void)setTimeSig:(NSInteger)numerator denominator:(NSInteger)denominator;

// Loop Tracktion — distinct du mode loop Objekat (loopModeEnabled dans EditViewModel).
// Ces méthodes pilotent uniquement l'état interne du moteur Tracktion.
// Le déclenchement est géré depuis ContentView quand le playhead entre dans la loopRegion.
- (void)setTracktionLoopRegionFrom:(double)start to:(double)end;
- (void)activateTracktionLoop;
- (void)deactivateTracktionLoop;
// Hors enregistrement : la boucle est donnée à la tête du contexte SANS jamais la déplacer (patch 0050,
// `PlayHead::setLoopRangeRollingIn`) — entre dans la région si elle est avant, boucle si elle est dedans, linéaire si elle
// est à la fin ou après. YES = la tête suit la boucle. Refusé (NO, rien fait) pendant un enregistrement.
- (BOOL)applyTracktionLoopFrom:(double)start to:(double)end enabled:(BOOL)on;
// Déplace le transport sans que la boucle recadre la position : désarme, se déplace (tête comprise), réarme comme ci-dessus.
- (BOOL)seekTo:(double)seconds keepingLoopFrom:(double)start to:(double)end enabled:(BOOL)on;
// État de la boucle côté moteur (tests, API debug) : transportLooping, isLooping, isRollingIntoLoop, plage en échantillons, tête.
- (NSDictionary<NSString*, NSNumber*>*)tracktionLoopState;

// Device
- (NSArray<NSString*>*)availableOutputDevices;
- (void)setOutputDevice:(NSString*)name;
/// The card the system takes by itself; nil when it has none.
- (NSString* _Nullable)systemOutputDeviceName;
/// The output card locked to the project in front (nil = none): if it goes away, it is closed and no other is taken.
- (void)setLockedOutputCard:(NSString* _Nullable)name;
/// No card open at all, while the locked one is waited for. `-setOutputDevice:` opens one again.
- (void)closeOutputCard;
/// The locked input card that is not there (its name; nil = none): the inputs do not open on another in its place.
- (void)setAwaitedInputCard:(NSString* _Nullable)name;
// Nom du device de sortie ACTUELLEMENT utilisé par le moteur (nil si aucun device ouvert).
// Sert à initialiser le picker de la toolbar sur la vérité moteur (et non le 1er de la liste).
// MENTIRA sous --no-audio (le device existe, non ouvert) : pour un AFFICHAGE, lire
// -audioDeviceSnapshot, seul à tester isOpen().
- (NSString* _Nullable)currentOutputDeviceName;

// Réglages audio avancés du device COURANT (menu « paramètres audio » de la toolbar).
// Fréquence d'échantillonnage et taille du buffer (= latence) proposées/appliquées via
// l'AudioDeviceSetup JUCE. Les listes dépendent du device ouvert ; vides si aucun device.
- (NSArray<NSNumber*>*)availableSampleRates;      // Hz
- (double)currentSampleRate;                       // Hz (0 si aucun device)
- (void)setSampleRate:(double)rate;
- (NSArray<NSNumber*>*)availableBufferSizes;       // frames
- (NSInteger)currentBufferSize;                    // frames (0 si aucun device)
- (void)setBufferSize:(NSInteger)frames;
- (void)setOverloadLimit:(double)limit;            // a test's: the load above which the sound is cut (0.98)

// Le device de sortie RÉELLEMENT en usage — jamais la config demandée, jamais le choix persisté.
// @see OBJAudioDeviceSnapshot. Thread principal.
- (OBJAudioDeviceSnapshot* _Nonnull)audioDeviceSnapshot;

// The virtual card (`--virtual-audio`): its configuration, the live signal on each input and the
// loopback delay it applies (`{ "active": false }` when it is off). Main thread.
- (NSDictionary<NSString*, id>* _Nonnull)virtualAudioStatus;
/// Chooses what input `channel` of the virtual card carries: `silence`, `sine`, `impulse` or
/// `loopback` (@see objvirtual::Signal). nil on success, otherwise why not.
- (NSString* _Nullable)setVirtualInputChannel:(NSInteger)channel signal:(NSString* _Nonnull)signal
                                    frequency:(double)frequency amplitude:(double)amplitude
                                       period:(double)period;

// The card's INPUTS, opened on demand (recording work). Closed at launch — opening one is what
// makes macOS ask for the microphone and switches AirPods to the call profile — they open with
// -openAudioInputs, on the SAME device as the output, and stay open until the device changes.
// Main thread throughout. Opening and closing are asynchronous like the other device changes:
// wait for `onAudioDeviceChanged` (AudioDeviceStatus.generation) before reading back.
/// nil on success (or already open), otherwise why not (no card, no inputs, refused by the OS).
/// `OBJInputsSeparateDeviceReason` when the output device has no inputs of its own (the AirPods
/// layout: speaker and microphone are two CoreAudio devices with one name) AND no microphone half can be
/// named — refused BEFORE anything is touched, the output keeps playing exactly as it was. When it CAN be
/// named, the microphone is opened as the input card, through the private aggregate.
/// A Bluetooth microphone is NOT instant: the call answers nil at once, the inputs open (or not) a
/// second or more later — `-inputsState` says where it stands, `-inputsFailureMessage` why it failed.
- (NSString* _Nullable)openAudioInputs;
/// 0 closed, 1 stabilising (a Bluetooth microphone waiting for the system to settle), 2 open, 3 failed.
- (NSInteger)inputsState;
/// Called on the main thread when the inputs were closed because a card they depend on is GONE (judged by UID,
/// once the device list has been stable for a second): `kind` 0 = the input card, 1 = the output card (the
/// aggregate cannot outlive it); `name` = that card's name; `tookInterrupted` = a recording was running and
/// has been ended cleanly (its take is delivered through `onRecordingFinished` BEFORE this call). For kind 0 the
/// choice of the input card is already back to "the output card's own"; nothing switches back when the card
/// returns.
@property (nonatomic, copy, nullable) void (^onInputCardLost)(NSInteger kind, NSString* _Nonnull name, BOOL tookInterrupted);
/// The output card has left the list for a moment, a headset changing profile, and is being taken again: nothing to decide yet.
- (BOOL)outputCardIsHeld;
/// TEST HOOK (`audio.virtual.set_present`): "unplugs" or "plugs back" the virtual second card.
- (NSString* _Nullable)setVirtualInputCardPresent:(BOOL)present;
/// TEST HOOK (`audio.virtual.capture`): keeps what the virtual card plays, then writes it.
- (NSString* _Nullable)captureVirtualOutput:(BOOL)on seconds:(double)seconds to:(NSString* _Nullable)path;
/// The same for the second OUTPUT card (`out2:N`).
- (NSString* _Nullable)setVirtualOutputCardPresent:(BOOL)present;
/// TEST HOOK: the second output card stays listed and refuses to open, until the next call above.
- (NSString* _Nullable)breakVirtualOutputCard;
/// Why the last opening failed (the state machine gave up, the frequency rule refused, the system said no); nil otherwise.
- (NSString* _Nullable)inputsFailureMessage;
/// YES when the inputs listed under the output device's name belong to ANOTHER device (AirPods), which
/// `-openAudioInputs` refuses: JUCE would build an aggregate and the profile switch (call mode) makes
/// CoreAudio restart it from its own thread while the main thread is still opening it — a crash.
/// Re-asked of the system each time (@see OBJCoreAudioProbe.h); NO for a card whose inputs are its
/// own, for one with no inputs at all, and for no device. Main thread.
- (BOOL)audioInputsAreOnSeparateDevice;
// The INPUT card, when it is not the output card (lot D). The inputs come from the OUTPUT card unless
// another one is CHOSEN, by CoreAudio UID (a name is not an identity). Only a choice: it is remembered
// while the inputs are closed, and used when they open (-openAudioInputs). Main thread.
/// The cards that have input channels, as `{uid, name, channels, same_as_output}`, re-read from the system.
/// The output card's own entry is `same_as_output` (choosing it is choosing nil). Never lists the private
/// aggregate the engine builds. Under `--virtual-audio`: the virtual cards.
- (NSArray<NSDictionary<NSString*, id>*>* _Nonnull)availableInputDevices;
/// The chosen input card's UID; nil = the output card's own inputs (the default).
- (NSString* _Nullable)currentInputDeviceUID;
/// Chooses the input card (nil or the output card's UID = the same card). If the inputs are open they are
/// closed and opened again on the new card. nil on success, otherwise why not (no such card, a recording
/// is running, the new card would not open).
- (NSString* _Nullable)setInputDevice:(NSString* _Nullable)uid;
- (void)closeAudioInputs;
- (BOOL)audioInputsOpen;
/// The names of the open card's input channels, in order (empty while closed).
- (NSArray<NSString*>* _Nonnull)audioInputChannelNames;
/// Every input the engine describes — one mono per channel plus one stereo per neighbouring pair
/// (2N - 1) — as `{name, first, count, enabled}`. Empty while the inputs are closed.
- (NSArray<NSDictionary<NSString*, id>*>* _Nonnull)audioInputDevices;
/// Peak of each DEVICE input channel since the last call, in dB (floor -120), then cleared.
/// Empty while the inputs are closed.
- (NSArray<NSNumber*>* _Nonnull)audioInputPeaksDb;
/// Like `audioInputPeaksDb` but read off an accumulator of its own, so that it never takes the peaks the Inputs tab's
/// meters read: the loudness of each DEVICE input channel since the last call, in dB (floor -120), cleared by the read.
/// The picture of a take being recorded polls it (L11). Empty while the inputs are closed.
- (NSArray<NSNumber*>* _Nonnull)audioInputRecordPeaksDb;
/// Declares which neighbouring channels are one stereo input: the FIRST channel of each pair
/// (0 = channels 1+2). Overlapping pairs (1+2 and 2+3) coexist. Re-describes the inputs at once.
- (void)setAudioInputStereoPairs:(NSArray<NSNumber*>* _Nonnull)firstChannels;
/// The pairs actually in force (declared, inside the card, sorted, no duplicate).
- (NSArray<NSNumber*>* _Nonnull)audioInputStereoPairs;
/// MONITORING: hears an input (`first`/`count` as `audioInputDevices` gives them) in the mix, through
/// a hidden track of the Edit that the model knows nothing about — so the app's solo, which works on
/// the model's gains, does not silence it. nil on success, otherwise why not (inputs closed, no such
/// input). The state lives with the ENGINE, not with the project: it survives a new project, an
/// opened one and a tab switch (the Edit is never replaced), and is dropped when the inputs close,
/// when the card changes and when the input stops existing (a pair taken apart).
- (NSString* _Nullable)setAudioInputMonitor:(BOOL)on first:(NSInteger)first count:(NSInteger)count;
/// The inputs being monitored right now, as `{first, count}`, ordered.
- (NSArray<NSDictionary<NSString*, NSNumber*>*>* _Nonnull)audioInputMonitors;
/// The LISTENING level of an input, in dB (a true gain, -24...+24 in the Inputs tab), applied on its hidden
/// track AFTER the point where the recording is taken: the file is the same whatever it is. It belongs to
/// the engine, like the monitoring itself (not saved; forgotten when the inputs close or the input stops
/// existing). nil on success, otherwise why not (inputs closed, no such input).
- (NSString* _Nullable)setAudioInputMonitorGain:(float)db first:(NSInteger)first count:(NSInteger)count;
/// The listening level of an input in dB (0 when none was set).
- (float)audioInputMonitorGainFirst:(NSInteger)first count:(NSInteger)count;

// RECORDING (@see docs/plan_enregistrement_audio.md). One hidden track per input, targeted by the input
// device (the same track that carries the monitoring); Tracktion's transport records into it and does
// the latency compensation (device + graph). Main thread throughout.
/// Prepares the inputs that are about to record (`{first, count}` each): their hidden track exists and is
/// targeted, so that pressing record needs no graph rebuild. Replaces the previous set. Harmless while the
/// inputs are closed (nothing is prepared). Not saved.
- (void)setAudioInputsArmed:(NSArray<NSDictionary<NSString*, NSNumber*>*>* _Nonnull)inputs;
/// Starts recording the given inputs: audio ones `{first, count, path}` — the WAV file each one writes,
/// 32-bit float at the device's rate; MIDI ones `{midi: deviceID, zone: uuid}` — the zone must be armed
/// (`-setMidiZones:`), a MIDI take is its notes, in absolute seconds (see `onRecordingFinished`). Stopped: records from the transport position, playing: punches in at the current
/// position. nil on success, otherwise why not (nothing is left half-started).
- (NSString* _Nullable)startRecordingInputs:(NSArray<NSDictionary<NSString*, id>*>* _Nonnull)inputs;
/// Ends the recording and lets the transport roll on (a punch-out): the head does not move, the takes are delivered
/// through `onRecordingFinished` before this returns. Nothing when no recording runs. `-stop` ends both.
- (void)stopRecordingKeepingPlayback;
- (BOOL)isRecordingNow;
/// TEST HOOK (`rec.start debug_stall_ms`): the next `startRecordingInputs:` keeps the main thread busy that many
/// milliseconds once the take has started, before giving the run loop back — a main thread that is late for the
/// engine's deferred bookkeeping (what a Debug build redrawing at the press does). One shot; 0 = nothing.
@property (nonatomic) NSInteger debugRecordStallMs;
/// TEST HOOK (`audio.debug.broadcast_change`): makes juce::AudioDeviceManager broadcast a change that changes nothing.
- (void)debugBroadcastAudioDeviceChange;
/// Called on the main thread when a recording is over, however it ended (-stop, a position change, the
/// card). Each take is `{first, count, path, origin, length, sampleRate}`: the file, the timeline instant
/// of its first sample and its length in seconds. The clips the engine made are already gone from the
/// hidden tracks; the files stay. A MIDI zone's take is `{zone, device, origin, length, notes: [{pitch,
/// start, end, velocity}], expressions: [{kind, time, value}]}` — seconds on the timeline (kind = `MidiExpressionKind.code`); a zone where nothing was played has an empty `notes`.
@property (nonatomic, copy, nullable) void (^onRecordingFinished)(NSArray<NSDictionary<NSString*, id>*>* _Nonnull takes);
/// The PASSES of the recording that just finished (engine patch 0050, docs/plan_enregistrement_audio.md "Rec en boucle"):
/// the journal of the recording clock, one `{clock, timeline}` per discontinuity of the head (seconds; the first is the
/// anchor at the press, the next ones every loop wrap or jump). `clock` is the time the recording's files and MIDI notes are
/// written in (it advances one second per second of file, never rebased by a loop edit); `timeline` is where the head was
/// then. Valid when `onRecordingFinished` is called (and until the next recording starts); empty when nothing was journaled.
@property (nonatomic, readonly, copy) NSArray<NSDictionary<NSString*, NSNumber*>*>* _Nonnull lastRecordJournal;
/// The CURRENT pass of the recording that runs, read LIVE from the journal: `start` = where it began on the timeline (seconds; the
/// red block of a recording through a loop grows from there), `laps` = how many times the head has jumped since the anchor (0 = still
/// the first pass). nil when no recording runs or the clock is not anchored yet.
/// `clock` = the instant of the recording clock it began at.
- (NSDictionary<NSString*, NSNumber*>* _Nullable)recordPassNow;
/// The journal of the recording that runs, read LIVE: the same `{clock, timeline}` points as `lastRecordJournal`. Empty when
/// nothing records.
- (NSArray<NSDictionary<NSString*, NSNumber*>*>* _Nonnull)recordJournalNow;

// MIDI INPUTS (rec3-midi). Tracktion's own MIDI devices — physical ones, the "All MIDI Ins" virtual one
// (`all_midi_in`) and, under `--virtual-midi`, "OBJ Virtual MIDI". Independent of the audio inputs: they
// exist whether or not the card's inputs are open. Main thread.
/// Every MIDI input the engine knows (the per-track devices left out): `{id, identifier, name, virtual,
/// computerKeyboard, enabled}`. `id` is Tracktion's device id (stable across launches for a given piece of hardware).
- (NSArray<NSDictionary<NSString*, id>*>* _Nonnull)midiInputDevices;
/// The loudest note-on velocity (0...127) seen on each device since the last read, by device id, only for
/// the devices that played something. Reading clears.
- (NSDictionary<NSString*, NSNumber*>* _Nonnull)midiInputActivity;

// MIDI OUTPUTS for a controller's feedback (MIDI mapping, step 2: the LED rings of a Midi Fighter Twister). Plain CoreMIDI
// destinations through JUCE's `MidiOutput`, NOT Tracktion's output devices (those belong to the Edit's tracks): a feedback
// message is sent now, outside any graph. Main thread.
/// Every MIDI destination of the system: `{identifier, name}`.
- (NSArray<NSDictionary<NSString*, NSString*>*>* _Nonnull)midiOutputDevices;
/// Sends one short message (status, data1, data2) to the destination `identifier`, opening it the first time (kept open
/// afterwards). NO if the destination cannot be opened.
- (BOOL)sendMidiToOutput:(NSString* _Nonnull)identifier status:(int)status data1:(int)data1 data2:(int)data2;
/// Closes every destination opened by `-sendMidiToOutput:…` (they reopen on the next send).
- (void)closeMidiOutputs;
/// The note events of the MIDI devices a recording listens to, since the last call, for the picture of the take being
/// made (L11): per device id, oldest first, each `{pitch, velocity (0...127), on (0/1), age_ms}`, the age counted at the
/// moment of this call. Reading empties them. Empty unless a recording runs: the engine keeps nothing otherwise, and
/// drops an event rather than make a MIDI thread wait (a picture, not the recording). Main thread.
- (NSDictionary<NSString*, NSArray<NSDictionary<NSString*, NSNumber*>*>*>* _Nonnull)drainLiveRecordMidi;
/// Called on the main thread after the list of MIDI devices changed (a device plugged, unplugged, enabled).
/// Carries nothing: the receiver re-reads `-midiInputDevices`.
@property (nonatomic, copy, nullable) void (^onMidiDevicesChanged)(void);
/// The MIDI zones that are ARMED, each `{zone, device, instrument?}`: `zone` the group's uuid, `device` a
/// MIDI input id, `instrument` the zone's virtual instrument `{pluginKey, identifier, format, name,
/// stateXML?}`. Each gets a hidden track playing the device through the instrument (one track per ZONE: a
/// device may feed several), released when the zone leaves the list. Replaces the previous set; kept as is
/// while a recording runs. Not saved.
- (void)setMidiZones:(NSArray<NSDictionary<NSString*, id>*>* _Nonnull)zones;
/// The zones that have their hidden track right now (uuids).
- (NSArray<NSString*>* _Nonnull)midiZonesLive;

/// GROUP MONITORING: the groups that play their input LIVE through their own chain (FX or instrument, fader, stem, Main),
/// each `{group, first, count}` or `{group, device}` (a MIDI input id). Heard only while the playhead is inside the group,
/// playing or stopped; independent of `-setAudioInputMonitor:…` (both may be heard), of the arming and of the recording.
/// Replaces the previous set. An input that is not there is waited for. Not saved.
- (void)setMonitoredGroups:(NSArray<NSDictionary<NSString*, id>*>* _Nonnull)groups;
/// The groups whose container really holds a live input right now (uuids).
- (NSArray<NSString*>* _Nonnull)monitoredGroupsLive;

// MARK: Input chains (plan_groupes_midi.md, E8)
//
// An INPUT HOST is an id (a uuid chosen by the app) that names a chain laid on an input's hidden track, so that the
// ordinary plugin calls (`addPlugin:toObjectID:`, `compileUserRackForObjectID:`, `setInstrument:forObjectID:`…) work on
// it like on a stem. An AUDIO host carries FX in front of the listening gain (`[FX…, ObjGain]`); a MIDI host carries
// ONE instrument. Both are heard through the Main (its FX and volume apply). Nothing here is recorded: a take is
// taken from the device, before the track. A host is MOUNTED while registered (its plugins live); the app registers
// lazily — only a chain that is heard or open.
///
/// Registers the audio host `hostID` on the input `(first, count)`. YES if the input is live and its hidden track
/// exists (the chain can be compiled); NO if the input is absent (the host is kept, dormant: re-register it when the
/// card changes).
- (BOOL)registerAudioInputHost:(NSString* _Nonnull)hostID first:(NSInteger)first count:(NSInteger)count;
/// Registers the MIDI host `hostID` on the device `deviceID`. YES when its hidden track exists.
- (BOOL)registerMidiInputHost:(NSString* _Nonnull)hostID device:(NSString* _Nonnull)deviceID;
/// Tears a host down: editors closed, plugins purged (parked, so a re-mount is cheap), track dropped unless the
/// input is still wanted for another reason. A host never registered is ignored.
- (void)unregisterInputHost:(NSString* _Nonnull)hostID;
/// Whether `hostID` resolves to a live chain right now.
- (BOOL)inputHostIsLive:(NSString* _Nonnull)hostID;
/// Hears (or stops hearing) a MIDI input through the instrument of its host. nil on success, otherwise why not (no
/// host with an instrument on that device). Not saved.
- (NSString* _Nullable)setMidiInputMonitor:(BOOL)on device:(NSString* _Nonnull)deviceID;
/// The LISTENING level of a MIDI input, in dB: an ObjGain at the end of its host's hidden track, after the instrument and
/// the effects behind it. Hearing only; held by the engine, not saved, applied when the host is mounted. nil on success.
- (NSString* _Nullable)setMidiInputMonitorGain:(float)db device:(NSString* _Nonnull)deviceID;
/// The listening level of a MIDI input in dB (0 until one was set).
- (float)midiInputMonitorGainDevice:(NSString* _Nonnull)deviceID;
/// The MIDI devices heard through an input chain (ids).
- (NSArray<NSString*>* _Nonnull)midiInputMonitors;
/// The COMPUTER KEYBOARD's MIDI input (« Computer Keyboard », a Tracktion virtual device created once at startup
/// and always listed in `-midiInputDevices` with `computerKeyboard = YES`). Plays one note into it — straight into
/// the device, never through "All MIDI Ins" — on channel 1. NO when the note is out of range or the device is
/// missing. Main thread.
- (BOOL)sendComputerKeyboardNote:(NSInteger)note velocity:(NSInteger)velocity on:(BOOL)on;
/// `--virtual-midi` only. `{active, device_id, name, sent, pending}`.
- (NSDictionary<NSString*, id>* _Nonnull)virtualMidiStatus;
/// `--virtual-midi` only. Plays events into the virtual device at `delay_ms` from now each: `{kind: "on"|"off"|"cc",
/// note, velocity?, channel?, delay_ms?}` (for "cc": `note` is the controller, `velocity` the value). `device` (a MIDI input id) defaults to the virtual one; what goes
/// to the virtual device also reaches "All MIDI Ins", as a physical device's would. nil on success.
- (NSString* _Nullable)sendVirtualMidiEvents:(NSArray<NSDictionary<NSString*, id>*>* _Nonnull)events
                                      device:(NSString* _Nullable)deviceID;

// CONTROL MAPPING — the MIDI side (docs/plan_midi_mapping.md 2.3 / 2.4, increment 2; engine patch 0052). The engine
// asks a filter BEFORE it routes an incoming MIDI message (to the instruments, a recording, "All MIDI Ins"): a message
// a mapping owns is CONSUMED — whether or not its target is active — and arrives here instead, as an event. The rules
// (a note let through keeps its note-off, learning consumes all, the bounded queue) are in OBJControlMidiFilter.h.
// The computer keyboard's input and "All MIDI Ins" are never looked at.
/// Tells the filter which sources are mapped. `entries`: one per device, `{device: <MIDI input id>, cc: [<(channel-1)*128 +
/// controller>], notes: [<(channel-1)*128 + note>]}` (NSNumbers); `learning` consumes EVERYTHING that comes from a device.
/// An empty array and NO = nothing is consumed. Replaces the previous snapshot as a whole; main thread.
- (void)setControlMidiSnapshot:(NSArray<NSDictionary<NSString*, id>*>* _Nonnull)entries learning:(BOOL)learning;
/// Called on the MAIN thread with the messages the filter consumed since the last call, oldest first, CCs of one source
/// coalesced (a 0 or a 127 is never dropped). Each `{device, kind: "cc"|"on"|"off", channel (1…16), number, value (0…127;
/// 0 for an off), t (seconds, monotonic: ProcessInfo.systemUptime's clock, taken on the thread that delivered it)}`.
@property (nonatomic, copy, nullable) void (^onControlMidiEvents)(NSArray<NSDictionary<NSString*, id>*>* _Nonnull events);
/// `{installed, learning, devices: [{id, cc, notes}] (the snapshot: how many sources are mapped per device), held_notes:
/// [{id, held}] (the note-ons the filter let through whose note-off has not come, per device), consumed, passed, ignored,
/// dropped, coalesced, delivered, queued}`.
- (NSDictionary<NSString*, id>* _Nonnull)controlMidiFilterStatus;
/// Zeroes the counters (a test's start).
- (void)resetControlMidiCounters;

// Appelé sur le thread PRINCIPAL à chaque fois que juce::AudioDeviceManager diffuse un
// changement (device ouvert / fermé / redémarré, taux ou buffer changés, liste de devices
// changée). Coalescé par JUCE. Ne porte rien : le récepteur relit -audioDeviceSnapshot
// (une vérité, un lecteur).
@property (nonatomic, copy, nullable) void (^onAudioDeviceChanged)(void);

@end

// Instantané du device de sortie RÉELLEMENT ouvert par le moteur — jamais la config demandée
// (AudioDeviceSetup, qui peut différer si JUCE a choisi le taux/buffer le plus proche), jamais
// le choix persisté de l'utilisateur (AudioOutputDevice.shared, qui survit à un débranchement).
// C'est l'unique vérité pour un affichage (titre de fenêtre, API).
@interface OBJAudioDeviceSnapshot : NSObject
@property (nonatomic, copy, nullable) NSString* deviceName;   // nil = aucun device de sortie OUVERT
@property (nonatomic, copy, nullable) NSString* deviceType;   // "CoreAudio"…
@property (nonatomic) double    sampleRate;                    // Hz, 0 si deviceName == nil
@property (nonatomic) NSInteger bufferSize;                    // frames, 0 si deviceName == nil
@property (nonatomic) NSInteger outputChannels;                // canaux de sortie ACTIFS
@property (nonatomic) NSInteger inputChannels;                 // canaux d'entrée ACTIFS (0 = entrées fermées)
@property (nonatomic) BOOL      running;                        // dev->isPlaying()
// Les entrées de cette carte sont un AUTRE périphérique de même nom (AirPods) : non prises en charge
// (@see -audioInputsAreOnSeparateDevice). Toujours NO une fois les entrées ouvertes ou sans carte.
@property (nonatomic) BOOL      inputsSeparate;
// Idem, ET aucun micro n'est nommable (@see -separateInputSiblingUID) : l'ouverture sera refusée — l'onglet Entrées le dit
// d'avance. Faux dès qu'un micro frère existe (il s'ouvre alors par l'agrégat privé).
@property (nonatomic) BOOL      inputsSeparateUnnamed;
// The chosen INPUT card (@see -setInputDevice:): its UID and name, nil when the inputs are the output card's.
@property (nonatomic, copy, nullable) NSString* inputDeviceUID;
@property (nonatomic, copy, nullable) NSString* inputDeviceName;
// Where opening the inputs stands: 0 closed, 1 stabilising (a Bluetooth microphone waiting for the system to
// settle), 2 open, 3 failed (`inputsMessage` says why). @see -inputsState.
@property (nonatomic) NSInteger inputsState;
@property (nonatomic, copy, nullable) NSString* inputsMessage;
// Ce que la politique de fréquence a décidé de la carte (@see Shared/OBJSampleRatePolicy.h) :
// 0 = adopt (la fréquence de la carte est prise telle quelle), 1 = fallback (inutilisable, la
// carte a été ramenée à `sampleRate`), 2 = outOfRangeKept (inutilisable mais rien de mieux à
// proposer, gardée), 3 = unknown (pas de carte ouverte). Une décision que la carte a quittée
// depuis (changement externe) est rendue comme `adopt`.
@property (nonatomic) NSInteger rateDecision;
// La fréquence que la carte avait AVANT la décision (celle qui a été refusée, pour 1 et 2).
@property (nonatomic) double    deviceRateBeforeDecision;
@end

// Declared LAST on purpose (@see the note on @class OBJAudioDeviceSnapshot at the top): a nullability
// annotation wakes -Wnullability-completeness for every line of the file that follows it.
/// The reason `-openAudioInputs` answers when the inputs are a separate device (compare, do not parse).
FOUNDATION_EXPORT NSString* _Nonnull const OBJInputsSeparateDeviceReason;
/// The answer of `-openAudioInputs` while the input card locked to the project is not there.
FOUNDATION_EXPORT NSString* _Nonnull const OBJInputCardAwaitedReason;
/// The output card, or the chosen input card, is itself a group of devices: no aggregate can be made with it.
FOUNDATION_EXPORT NSString* _Nonnull const OBJInputsOutputIsGroupReason;
FOUNDATION_EXPORT NSString* _Nonnull const OBJInputsInputIsGroupReason;

// Declared down here with its annotations for the same reason as the constant above: a plain pointer
// declaration earlier in the file would add a -Wnullability-completeness warning.
@interface OBJEngineCore (VolumeEject)
// A volume is about to go (an eject OBJEKAT approved, a drive pulled): the clips on it have just been
// removed, and this makes the engine LET GO of the descriptors their readers held — it rebuilds the
// playback graph NOW (the stock engine does it ~120 ms later, `Edit::restartPlayback`'s damper) so the
// nodes that owned the readers die, then drops the engine's own handles on each file (the audio file
// cache, the thumbnails). Nothing is deleted and nothing is re-read: the files are not changing, they are
// leaving. Main thread. Needs engine patch 0054. @see EditViewModel+VolumeEject
- (void)releaseAudioReadersForPaths:(NSArray<NSString*>* _Nonnull)paths;
// The playback graph a rebuild replaced stays alive (with the file readers its nodes own) until the audio
// thread has swapped to the new one AND somebody frees the slot: this frees it. Does nothing while nothing
// is stale, so it is called again and again while waiting for descriptors to close. Main thread.
- (void)releaseStalePlaybackGraph;
@end

#endif /* OBJEngineCore_h */
