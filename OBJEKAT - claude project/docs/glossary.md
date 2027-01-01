# Glossary FR → EN → ES

OBJEKAT's vocabulary, settled once and for all. It holds for the interface's three languages
AND for the code: a `soundObject` in Swift, an "objet sonore" on screen and a `sound object` in
English must name the same thing, otherwise the documentation stops being readable.

The rule is the **calque**: the project's own vocabulary is followed rather than that of a
commercial DAW. A sound object is not a "clip", a sound library is not a "browser" — those
words would carry habits that are not OBJEKAT's.

The French column comes first because that is where the vocabulary was born; it is the
source, not a translation.

## Concepts

| French | English | Spanish | note |
|---|---|---|---|
| objet sonore | sound object | objeto sonoro | the GENERIC term: any object on the timeline (clip, group, aux, MIDI), in Schaeffer's sense — the type `SoundObject`, unchanged |
| consolider | consolidate | consolidar | bake a sub-tree once and lay it down as N linked instances |
| dé-consolider | deconsolidate | desconsolidar | detach one instance: it becomes an ordinary, independent object again |
| objet consolidé (« consolidé ») | consolidated object | objeto consolidado | the thing consolidating creates: shared content laid down in N instances |
| définition (d'un consolidé) | definition | definición | the recorded content, shared by every instance |
| exemplaire | instance | ejemplar | one occurrence of a definition in the timeline |
| modifications (réglage d'un consolidé) | edits | cambios | the setting of a consolidated object that says what closing an edit does to its other instances: Demander / Partout / Variante — Ask / Everywhere / Variant — Preguntar / En todas / Variante. In code `closeMode` (`ask`, `propagate`, `variant`). The whole selector is greyed (highlighted but dimmed, one tooltip « Un seul exemplaire : les modifications s'appliquent toujours. » — « Only one instance: changes always apply. » — « Una sola instancia: los cambios siempre se aplican. ») when the object has no other instance |
| mémoriser (boîte de fermeture d'un consolidé) | remember | recordar | the check box of the Ask dialogue: stores the chosen answer (Partout / Variante) as the object's `closeMode` |
| racine neutre (contenu d'un consolidé) | neutral root | raíz neutra | a content root that is a mere frame around its children (nothing of its own, window = their span), evaluated live; detaching an instance leaves it out |
| enveloppe (contenu d'un consolidé) | wrapper | envoltorio | the neutral group created around a content that was a lone clip, the first time something is dropped into the open object: it keeps the clip's window and holds the clip beside the new material |
| variante (d'un consolidé) | variant | variante | the consolidated object an instance leaves for when it is closed in "variant": a new definition (revision 1, "Name 2"), the others unchanged |
| baker / baké | bake / baked | renderizar / renderizado | the render that freezes a sub-tree into a wave |
| source ARA | ARA source | fuente ARA | the ARA plugin (Melodyne) an audio object is played THROUGH, ahead of its chain; not an insert. The type `ARASource` |
| archive ARA | ARA archive | archivo ARA | the plugin's saved state (its retouches), captured live and written into the session; what re-creates an instance |
| sonothèque | sound library | sonoteca | the audio file browser |
| sonie (LUFS) | loudness (LUFS) | sonoridad (LUFS) | ITU-R BS.1770-4 / EBU R128 measurement of the render: M momentary (400 ms), S short-term (3 s), I integrated (gated) |
| plage de sonie (LRA) | loudness range (LRA) | rango de sonoridad (LRA) | EBU Tech 3342: the spread of the short-term loudness, 10th to 95th percentile |
| choix de canal d'un câble (« pick ») | channel choice on a cable (pick) | elección de canal de un cable (pick) | what a stereo cable carries on: Stereo, Left, Right or Sum; written as a pick, an entry of a chain that is neither a card nor a plugin |
| crête vraie (TP) | true peak (TP) | pico real (TP) | the peak of the 4× oversampled signal, in dBTP — what the samples alone do not show |
| groupe | group | grupo | a submix; a container clip, not a folder of tracks |
| dissoudre un groupe | ungroup | desagrupar | the only departure from the calque: "disband" is not said in an interface |
| fenêtre (d'un objet) | window | ventana | its bounds, which also cut its effect chain |
| bus infini | infinite bus | bus infinito | an aux or a group that runs the length of the project |
| stem | stem | stem | an output bus; unchanged, the word is already English |
| envoi | send | envío | goes up towards an aux, never down |
| aux | aux | aux | the object that only receives sends |
| zone temporelle | time selection | selección temporal | the selection in time, independent of the objects |
| marqueur | marker | marcador | a named INSTANT; on a marker lane, or carried by an object |
| région | region | región | a named SPAN; the same thing as a marker, with a length |
| ligne de marqueurs | marker lane | línea de marcadores | one row of the band under the ruler; shown or hidden one by one |
| commentaire | comment | comentario | a text laid on the timeline; no sound, no engine object |
| repères IN / OUT | IN / OUT markers | marcas IN / OUT |  |
| bande (d'automation) | (automation) lane | lane (de automatización) | `lane` is already the model's word |
| lane (rangée du modèle) | lane | lane | a row index, NOT the displayed row |
| piste | track | pista | in the Tracktion sense; the interface speaks of lanes |
| matière | material | contenido | what an object's window lets you see |
| curseur noir | playhead | cabezal | the playback cursor |
| coupe | cut | corte | the tool, and the gesture |
| montage en cascade | ripple edit | edición en cascada | removing a passage AND the time it took; bounded by the container |
| insérer du temps | insert time | insertar tiempo | opening a blank at the start of a ruler selection; what follows slides forward |
| fondu bombé | bulged fade | fundido abombado | above the diagonal: the level is reached at once |
| fondu creusé | hollowed fade | fundido hundido | below the diagonal: the level hangs back |
| fondu en S | S fade | fundido en S | the same power on each half, the second turned over: flat-steep-flat, or the reverse |
| pli d'un fondu | fade bend | pliegue del fundido | HOW FAR the curve leaves the straight line, 0…1; the family says which way |
| couture | seam | costura | the join between two adjacent objects of one lane; what one opens to make a crossfade |
| fondu enchaîné | crossfade | fundido encadenado | the zone two neighbours SHARE: nothing records one, the common zone IS it |
| zone commune | common zone | zona común | the overlap a crossfade is made of; its width is both fades' length |
| matière disponible | headroom | material disponible | how much further an edge can be pulled before the file runs out |
| aimantation | snap | snap / imantado |  |
| grille temporelle | time grid | rejilla temporal |  |
| carte de tempo | tempo map | mapa de tempo | the tempo points and time signature changes of the project, or of a group that has its own (`docs/spec/modele/tempo.md`); planned |
| tempo propre | own tempo | tempo propio | a group that carries its own tempo map instead of following the one above; planned |
| vitesse / demi-tons | speed / semitones | velocidad / semitonos |  |
| lecture inversée | reverse playback | reproducción invertida |  |
| boucle | loop | loop |  |
| solo tenu / temporaire | held / temporary solo | solo mantenido / temporal |  |
| lever un solo | clear a solo | levantar un solo |  |
| délier / relier | unlink / link | desvincular / vincular | for linked plugin instances |
| réglages | settings | ajustes |  |
| carte son | audio device | tarjeta de sonido |  |
| fréquence d'échantillonnage | sample rate | frecuencia de muestreo |  |
| latence / taille du buffer | latency / buffer size | latencia / tamaño del búfer |  |
| onglet | tab | pestaña | onglet de projet |
| fx link (bac de plugins partagé) | FX link (shared plugin bin) | fx link (bin de plugins compartido) | the name stays « fx link » in the three languages; a shared bin of plugins, one block in each member's chain |
| détacher / rattacher (un fx link) | detach / reattach | desvincular / volver a vincular | per host: the host keeps an independent copy, then realigns on the bin |
| section de sortie (d'un fx link) | output section | sección de salida | GONE since format 25 (signal view rework): an old file's output section becomes a « gain · pan » gain stage at the end of the bin |
| étage de gain | gain stage | etapa de ganancia | a built-in leaf of the chain, never in the browser: face « gain » (one dB box) or « gain · pan » (pan · volume · mute); no bypass, no editor. Replaces the chain's trims and the fx link's output section (format 25) |
| clé (sidechain) | key (sidechain) | clave (sidechain) | the signal of another object or stem that feeds a plugin's sidechain input; the word « sidechain » stays in the three languages for the feature, « clé / key / clave » names the source |
| toile (d'un script) | script canvas | lienzo | the resizable plot a script asks the app to draw (`script.canvas.*`): an image with axes, gestures, a history, layers, a transport |
| calque | layer | capa | an image a script lays over a canvas's base image; always covers the whole world |
| pinceau | brush | pincel | the stroke tool of the spectral editor (formerly « gomme / eraser »): like a spray can, it deposits intensity by DISTANCE, a pass depositing its quantity (%) |
| mode instantané | instant mode | modo instantáneo | canvas mode: each gesture is applied at once and is one history step |
| sélection (pondérée) | (weighted) selection | selección (ponderada) | canvas mode: gestures build an intensity 0–100 % over time × frequency, heard live, then applied |
| appliquer | apply | aplicar | seal the pending selection into ONE history step (≠ Valider, which closes the window and returns the result) |
| dessiner / effacer | draw / erase | dibujar / borrar | the selection's polarity: add intensity / subtract it (⌘ held flips it) |
| intensité | intensity | intensidad | how much of the gain a point of the selection receives, 0–100 % |
| original / résultat / différence | original / result / delta | original / resultado / diferencia | the three things one can listen to in a canvas: the source, what the operations make of it, and what they take away |
| spectrogramme | spectrogram | espectrograma | time × frequency × level, drawn as an image |
| clip vide | empty clip | clip vacío | a MIDI clip with no instrument of its own: it is played by the first ancestor group that carries one (its host); with no host it is silent. Volume, pan, fades, FX and sends are greyed |
| instrument de groupe | group instrument | instrumento de grupo | the virtual instrument a GROUP carries: it plays the empty MIDI clips below it. Below it: no audio, no aux, no consolidated instance, no second instrument |
| hôte (d'un clip vide) | host (of an empty clip) | anfitrión | the first ancestor group of an empty clip that carries an active instrument |
| rectangle d'entrée | input strip | rectángulo de entrada | an input of the Inputs tab drawn like a stem's strip (`StripStyle`, `InputStrip`): name, badges, meter, listening gain; a click opens the popup with the synoptic of its chain (`openInputStrip`, one at a time); ⇧ / ⌘ keep it, plain click toggles |
| règle du dépôt | drop rule | regla del soltado | an input's chain is COPIED only when the input is dragged and dropped (new zone, or an entirely empty group); recording and the source menu copy nothing |
| chaîne d'entrée | input chain | cadena de entrada | the FX of a card input, or the instrument of a MIDI input and the FX behind it: heard, never recorded (the recording is taken from the device, before it); mounted on the engine only while the input is heard or the chain is open |
| clavier ordinateur | Computer Keyboard | teclado del ordenador | the MIDI input fed by the computer's letter keys (Ableton's way): always listed, second after "All MIDI Ins"; its MODE (keys = notes) is a button of the transport bar and of its row, with no shortcut |
| octave du clavier | keyboard octave | octava del teclado | the base MIDI note under the `q` key, named like the piano roll (60 = C4); `w` down, `x` up |
| hôte d'entrée | input host | anfitrión de entrada | the stable id (uuid) an input's chain is addressed by, as a stem's is: `plugin.*` and the signal view take it as their host |
| rec en boucle | loop recording | grabación en bucle | recording while the playback loop is on: the head jumps back at every lap, the input is still ONE continuous file (or one MIDI sequence), and the zone gets one take per pass |
| passe | pass | pasada | one stretch of a recording through a loop over which the timeline advanced one second per second of file; the engine journals them (`OBJEngineCore.lastRecordJournal`) and `RecordLoopPlanner` turns them into takes |
| tour | lap | vuelta | one jump of the head back to the loop's start during a recording (`rec.status.lap`); the passes so far are `lap + 1` |
| horloge d'enregistrement | recording clock | reloj de grabación | the time the recording's files and MIDI notes are written in: anchored at the press, one second per second, NEVER rebased by a loop edit (engine patch `0050`) |
| séquence MIDI | MIDI sequence | secuencia MIDI | what a MIDI input played during a whole capture made through a loop, stored once and never edited (`MidiSequence`, format 37); the takes look through it |
| fenêtre d'une prise | take window | ventana de la toma | the part of its sequence a MIDI take holds as its own notes: the notes that begin in `[offsetBeats, offsetBeats + length)`; it resolves again when the take's edges move |
| carte d'entrée | input card | tarjeta de entrada | the sound card the recording inputs are taken from; the output card's own unless another one is chosen in the audio menu (`audio.set_input_device`, a CoreAudio UID) |
| Même carte que la sortie | Same card as the output | Misma tarjeta que la salida | the first row of the audio menu's « Input » section: the default, the inputs are the output card's own |
| agrégat privé | private aggregate | agregado privado | the CoreAudio device the engine builds, invisible to the user and to every list, to open an input card that is not the output card as ONE device (input first, output as the clock); the output card's name is what is shown |
| micro Bluetooth (bascule) | Bluetooth microphone (switch) | micrófono Bluetooth (cambio) | opening a headset's microphone flips it from music to the call profile; the engine waits for the system to settle (`stabilising`) before it builds the aggregate |
| mapping MIDI | MIDI mapping | mapeo MIDI | the link between a controller (a MIDI CC or note, later a key) and a function of the project (a setting, a switch, an action): `ControlMapping`, saved in the project (format 40). The window of the same name is opened from the Window menu only |
| mode mapping | mapping mode | modo mapeo | the top button of the MIDI mapping window (`ControlLearn`): one designates a function by touching it (or picks an action), then moves a controller, and the mapping is made. All the MIDI of the controllers is captured meanwhile; another controller moved while the function is still pending REPLACES the source |
| en attente (d'une fonction) | waiting (of a function) | en espera | the function designated in mapping mode that no controller has been bound to yet (`ControlLearn.pending`) |
| objets actifs (filtre) | active objects (filter) | objetos activos | the window's filter that lists only the mappings whose target is active: under the playhead (under the caret when stopped); an infinite bus, a bus plugin and an action always are |
| reprise (d'un mapping) | takeover | recuperación | what a continuous mapping does when the controller and the setting are not in the same place: Saut (`jump`, the setting takes the value at once) / Graduée (`scaled`, the default: it catches up proportionally, Ableton's « Value Scaling ») — Jump / Scaled — Salto / Graduada |
| mode expert (du mapping) | expert mode (of a mapping) | modo experto | the window's Expert switch: the columns that go beyond what learning sets up — Invert / Inverser, Min, Max (in the target's units), Mode, and « Send back » / Renvoyer (greyed, step 2). A habit of the user, not a setting of the project (`ControlLearn.expert`, `ControlExpert`) |
| mode (d'un mapping) | mode (of a mapping) | modo | how a control's value is read (`ControlMapping.Mode`): Continu / Continuous / Continuo (follows the controller), Bascule / Toggle / Alternar (each press flips: a switch flips, a parameter alternates between max and min), Momentané / Momentary / Momentáneo (pressed = max, released = min) |
| inverser (un mapping) | invert (a mapping) | invertir | the controller at full gives the low end of the travel and the other way round; the same thing as a min above a max |
| touche utilisateur | user key | tecla del usuario | a key of the computer keyboard (physical key code + held modifiers) used as the control of a mapping, as a button; served LAST, only for what the app did not take (`UserKeyRouter`, `UserKeyState`) |
| touche prise | taken key | tecla ocupada | a key the app, its menu or macOS already uses (`AppShortcutCatalog`, lists by `mapping.shortcuts`): learning and `mapping.add` refuse it, the app does not act on it while it is refused |
| touche en conflit | key in conflict | tecla en conflicto | a loaded mapping whose key is taken: kept in the file, flagged (red mark, `conflict`), inert until the key is free again |
| catalogue des raccourcis | shortcut catalogue | catálogo de atajos | `AppShortcutCatalog`: the declaration of every shortcut of the app (tools, transport, editing, navigation), of its menu and of the system, which the catalogue test checks against the code; with an interface the live menu is merged on top |
| touche réservée (clavier ordinateur) | reserved key (Computer Keyboard) | tecla reservada | a note or octave key of the Computer Keyboard input: refused BARE as a mapping's key, free with ⌘ ⌥ ⌃ or ⇧ |
| renvoi au contrôleur | feedback to the controller | retorno al controlador | the value sent back to the controller's motorised or lit control (`feedback` in the file); the window's column shows the saved box, greyed « étape 2 »: nothing acts on it before the output step |
| modèle de nom (d'export) | name template | plantilla de nombre | the string an export's file name is made from: `{keys}` among literal text (`{project} - {region}`). The keys are English when STORED (`{project}` `{region}` `{n:02}` `{date}` `{time}` `{format}` `{rate}` `{bits}`) and typed in the interface's language (`{projet}`, `{région}`, `{heure}`, `{fréq}`, `{fecha}`, `{proyecto}`…), the aliases being rewritten to the canonical form; an unknown `{key}` is kept as typed. `ExportNameTemplate` |

## What does not get translated

- The API's command names and their arguments: they are already in English and form a
  contract. Their descriptions and their error messages are in English **and are never
  localised** — a script must not depend on the language of the machine that hosts it.
- The keys of the session file (`<name>.objekat`, `<name>.json` before 25 September 2026): changing them would break existing projects.
  In particular `definitionID` and `objectDefinitions` keep their historical name on disk even
  though the concept they name is called "consolidated" everywhere else, code and screen alike
  (@see SessionSchema).
- The names of the folders created on disk (`samples/`, `consolidate/`, `waveforms/`, `Objekat/`).
  A consolidated object's wave and sidecar are written to `samples/consolidate/`; a project saved
  before this folder existed keeps its own in `samples/objects/`, which the app still reads —
  nothing is migrated automatically.
- The tool labels (`Edit`, `Vol.`, `Pan`, `Aux`, `Cut`): their INITIAL is the shortcut's
  key. Translating the word would move the letter, and the shortcut would no longer be readable in the name.
- The units: dB, dBFS, Hz, kHz, ms, st, %, BPM.
