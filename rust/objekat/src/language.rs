use crate::arguments::Arguments;

const SUPPORTED: [&str; 3] = ["fr", "en", "es"];

/// `--language=` pour ce lancement, sinon celle du système, sinon l'anglais. Rien n'est retenu.
pub fn current(arguments: &Arguments) -> &'static str {
    let asked = arguments.value("language").and_then(|code| SUPPORTED.into_iter().find(|s| *s == code));
    asked.unwrap_or_else(|| among(&objekat_systeme::ui_languages()))
}

/// La première que nous parlons, dans l'ordre du compte.
fn among(wanted: &[String]) -> &'static str {
    let known = |w: &String| SUPPORTED.into_iter().find(|s| w.split(['-', '_', '.']).next() == Some(*s));
    wanted.iter().find_map(known).unwrap_or("en")
}

/// Ce que l'app dit d'un projet. Les textes d'`objekat/Resources/Localizable.xcstrings`, mot pour mot ; le catalogue entier arrive au lot 5.
#[derive(Clone, Copy, Debug)]
pub enum Text {
    Untitled,
    SaveFailed,
    SaveFailedWhy,
    FolderMissing,
    NewerTitle,
    NewerInfo,
    NewerNoOverwrite,
    SendsTitle,
    SendsInfo,
    StemTitle,
    StemInfo,
    JoinTitle,
    JoinInfo,
    DroppedSends,
    DroppedSend,
    DroppedSendsInfo,
    AlreadyOpen,
    AlreadyOpenInfo,
    MarkerRowDefault,
    MarkerRow,
    LoopTitle,
    LoopInfo,
    LostTitle,
    LostInfo,
    LineSend,
    LineKey,
    SendUnknown,
    SendNotAux,
    SendSelf,
    SendDescends,
    SendStem,
    SendAncestor,
    SendOutOfStem,
    SendCycle,
    KeyAux,
    RetargetNoSend,
    RetargetExists,
    RetargetSame,
    StemChild,
    StemPicture,
    SendPaste,
    RefusalTitle,
    InstrumentSound,
    InstrumentAux,
    InstrumentBelow,
    InstrumentConsolidated,
    InstrumentAbove,
    AraSpeedCurve,
    ExportName,
    ExportReplaceTitle,
    ExportReplaceInfo,
    ExportMissingOne,
    ExportMissingMany,
    ExportMissingInfo,
    ExportFolderTitle,
    ExportFolderInfo,
    CardAbsent,
    CardStopped,
    NoCard,
    NothingToLock,
    PlayRefused,
    CardLostTitle,
    EjectExport,
    CardLostInfo,
    LatencyMin,
    LatencyBuffer,
    LatencyOff,
    LatencyPlugin,
    LatencyPlugins,
    LatencyRow,
    LatencyTotal,
    NoCardAvailable,
}

/// Le texte, ses `%1`, `%2`… remplacés.
pub fn say(language: &str, text: Text, values: &[&str]) -> String {
    let [fr, en, es] = match text {
        Text::CardAbsent => [
            "%1 — absente, le projet l’attend",
            "%1 — not there, the project waits for it",
            "%1 — ausente, el proyecto la espera",
        ],
        Text::LatencyMin => ["min (%1)", "min (%1)", "mín. (%1)"],
        Text::LatencyBuffer => ["Latence buffer : %1", "Buffer latency: %1", "Latencia del búfer: %1"],
        Text::LatencyOff => ["0 (éteint)", "0 (off)", "0 (apagado)"],
        Text::LatencyPlugin => ["Latence plugin : %1", "Plugin latency: %1", "Latencia del plugin: %1"],
        Text::LatencyPlugins => ["Latence des plugins : %1", "Plugins latency: %1", "Latencia de los plugins: %1"],
        Text::LatencyRow => ["%1 : %2", "%1: %2", "%1: %2"],
        Text::LatencyTotal => ["Latence totale : %1", "Total latency: %1", "Latencia total: %1"],
        Text::NoCardAvailable => {
            ["Aucune carte son disponible", "No audio device available", "Ninguna tarjeta de sonido disponible"]
        }
        Text::CardStopped => ["arrêtée", "stopped", "detenida"],
        Text::NoCard => ["Aucune carte son", "No audio device", "Ninguna tarjeta de sonido"],
        Text::NothingToLock => [
            "Aucune carte son n’est ouverte : rien à verrouiller.",
            "No audio device is open: nothing to lock.",
            "No hay ninguna tarjeta de sonido abierta: nada que bloquear.",
        ],
        Text::PlayRefused => [
            "La carte verrouillée au projet, « %1 », n’est pas là. Branchez-la, ou déverrouillez-la dans le menu audio.",
            "The card locked to the project, “%1”, is not there. Plug it in, or unlock it in the audio menu.",
            "La tarjeta bloqueada en el proyecto, «%1», no está. Conéctala o desbloquéala en el menú de audio.",
        ],
        Text::EjectExport => ["export en cours", "an export is running", "exportación en curso"],
        Text::CardLostTitle => ["La carte son a disparu", "The audio device is gone", "La tarjeta de sonido ha desaparecido"],
        Text::CardLostInfo => [
            "« %1 » est verrouillée au projet : la lecture s’est arrêtée, et aucune autre carte n’est prise. Elle sera reprise dès son retour.",
            "“%1” is locked to the project: playback has stopped, and no other card is taken. It is taken again as soon as it is back.",
            "«%1» está bloqueada en el proyecto: la reproducción se ha detenido y no se usa ninguna otra tarjeta. Se retoma en cuanto vuelve.",
        ],
        Text::ExportName => ["Export", "Export", "Exportación"],
        Text::ExportReplaceTitle => ["« %1 » existe déjà", "“%1” already exists", "«%1» ya existe"],
        Text::ExportReplaceInfo => [
            "Un fichier du même nom se trouve déjà dans « %1 ». Le remplacer ?",
            "A file of the same name is already in “%1”. Replace it?",
            "Ya hay un archivo con el mismo nombre en «%1». ¿Reemplazarlo?",
        ],
        Text::ExportMissingOne => [
            "%1 son est introuvable. Exporter quand même ?",
            "%1 sound can't be found. Export anyway?",
            "No se encuentra %1 sonido. ¿Exportar de todos modos?",
        ],
        Text::ExportMissingMany => [
            "%1 sons sont introuvables. Exporter quand même ?",
            "%1 sounds can't be found. Export anyway?",
            "No se encuentran %1 sonidos. ¿Exportar de todos modos?",
        ],
        Text::ExportMissingInfo => [
            "Ils risquent de manquer dans le fichier :\n%1",
            "They may be missing from the file:\n%1",
            "Pueden faltar en el archivo:\n%1",
        ],
        Text::ExportFolderTitle => ["Emplacement inaccessible", "Location unavailable", "Ubicación inaccesible"],
        Text::ExportFolderInfo => [
            "Le dossier « %1 » n'existe pas ou n'est pas accessible en écriture.",
            "The folder “%1” doesn't exist, or isn't writable.",
            "La carpeta «%1» no existe, o no admite escritura.",
        ],
        Text::Untitled => ["Sans titre", "Untitled", "Sin título"],
        Text::SaveFailed => ["Échec de l'enregistrement", "Could Not Save", "No se pudo guardar"],
        Text::SaveFailedWhy => [
            "Le projet « %1 » n'a pas été enregistré.\n\n%2\n\nVos modifications sont toujours ouvertes dans Objekat. Libérez de la place ou utilisez « Enregistrer sous… » pour les enregistrer ailleurs.",
            "The project “%1” was not saved.\n\n%2\n\nYour changes are still open in Objekat. Free some space, or use “Save As…” to save them elsewhere.",
            "El proyecto «%1» no se ha guardado.\n\n%2\n\nSus cambios siguen abiertos en Objekat. Libere espacio o utilice «Guardar como…» para guardarlos en otro lugar.",
        ],
        Text::FolderMissing => [
            "Le dossier du projet « %1 » est introuvable (supprimé, ou sur un disque débranché). Rien n'a été enregistré. Utilisez « Enregistrer sous… » pour l'enregistrer ailleurs.",
            "The folder of “%1” can no longer be found (deleted, or on a disk that is not connected). Nothing was saved. Use “Save As…” to save it elsewhere.",
            "No se encuentra la carpeta del proyecto «%1» (eliminada, o en un disco desconectado). No se ha guardado nada. Usa «Guardar como…» para guardarlo en otro lugar.",
        ],
        Text::NewerTitle => {
            ["Projet d'une version plus récente", "Project from a newer version", "Proyecto de una versión más reciente"]
        }
        Text::NewerInfo => [
            "« %1 » a été enregistré par une version plus récente d'Objekat. Certaines choses peuvent manquer ici.\n\nSon fichier ne sera pas modifié : ⌘S demandera où enregistrer.",
            "“%1” was saved by a newer version of Objekat. Some things may be missing here.\n\nIts file will not be changed: ⌘S will ask where to save.",
            "«%1» se guardó con una versión más reciente de Objekat. Aquí pueden faltar algunas cosas.\n\nSu archivo no se modificará: ⌘S preguntará dónde guardar.",
        ],
        Text::NewerNoOverwrite => [
            "« %1 » vient d'une version plus récente d'Objekat : son fichier ne peut pas être remplacé. Choisissez un autre nom.",
            "“%1” comes from a newer version of Objekat: its file cannot be replaced. Choose another name.",
            "«%1» viene de una versión más reciente de Objekat: su archivo no se puede reemplazar. Elija otro nombre.",
        ],
        Text::SendsTitle => {
            ["Des envois peuvent sonner autrement", "Some sends may sound different", "Algunos envíos pueden sonar distinto"]
        }
        Text::SendsInfo => [
            "Les envois suivent maintenant le volume, le pan, les fondus et les bords des groupes qui contiennent leur objet, et leurs plugins passent avant le volume. Sur ces objets, le son envoyé peut changer :\n\n%1\n\nLe bouton « Suivre le volume et le pan » de chaque envoi permet de couper le suivi du volume et du pan.",
            "Sends now follow the volume, pan, fades and edges of the groups that hold their object, and their plugins come before the volume. On these objects, what is sent may change:\n\n%1\n\nThe “Follow volume and pan” button of each send turns off following the volume and pan.",
            "Los envíos siguen ahora el volumen, el paneo, los fundidos y los bordes de los grupos que contienen su objeto, y sus plugins pasan antes del volumen. En estos objetos, el sonido enviado puede cambiar:\n\n%1\n\nEl botón «Seguir el volumen y el paneo» de cada envío permite dejar de seguir el volumen y el paneo.",
        ],
        Text::StemTitle => {
            ["Dans quel stem placer le groupe ?", "Which stem should hold the group?", "¿En qué stem colocar el grupo?"]
        }
        Text::StemInfo => [
            "Les objets sélectionnés ne sont pas tous sur le même bus. Un groupe est un sous-mix : il sort par un seul stem, et tout son contenu le suivra.",
            "The selected objects aren't all on the same bus. A group is a submix: it leaves through a single stem, and everything inside it will follow.",
            "Los objetos seleccionados no están todos en el mismo bus. Un grupo es una submezcla: sale por un solo stem, y todo su contenido lo seguirá.",
        ],
        Text::MarkerRowDefault => ["Marqueurs", "Markers", "Marcadores"],
        Text::MarkerRow => ["Ligne %1", "Lane %1", "Línea %1"],
        Text::JoinTitle => ["Réunir après la coupe ?", "Join after the cut?", "¿Unir tras el corte?"],
        Text::JoinInfo => [
            "La zone traverse : %1.\n\nRéunir : les groupes et les aux ne sont pas coupés, l’opération se fait dedans et ils s’allongent ou raccourcissent.\nGarder coupés : chacun est coupé en morceaux.",
            "The zone crosses: %1.\n\nJoin: the groups and auxes are not cut, the edit happens inside them and they get longer or shorter.\nKeep cut: each one is split into pieces.",
            "La zona atraviesa: %1.\n\nUnir: los grupos y los aux no se cortan, la edición se hace dentro y se alargan o acortan.\nMantener cortados: cada uno se divide en trozos.",
        ],
        Text::DroppedSends => ["Envois retirés", "Sends removed", "Envíos quitados"],
        Text::DroppedSend => [
            "Un envoi visait un aux qui n'est pas dans la copie : il a été retiré, avec ses plugins et sa courbe.",
            "One send aimed at an aux that is not in the copy: it was removed, with its plugins and its curve.",
            "Un envío apuntaba a un aux que no está en la copia: se quitó, con sus plugins y su curva.",
        ],
        Text::DroppedSendsInfo => [
            "%1 envois visaient un aux qui n'est pas dans la copie : ils ont été retirés, avec leurs plugins et leurs courbes.",
            "%1 sends aimed at an aux that is not in the copy: they were removed, with their plugins and their curves.",
            "%1 envíos apuntaban a un aux que no está en la copia: se quitaron, con sus plugins y sus curvas.",
        ],
        Text::LoopTitle => ["Ce geste ferme une boucle", "This gesture closes a loop", "Este gesto cierra un bucle"],
        Text::LoopInfo => [
            "Couper un envoi l’éteint sans le supprimer. Couper une clé la retire. Annuler le geste remet tout en place.",
            "Cutting a send turns it off without deleting it. Cutting a key removes it. Taking the gesture back restores everything.",
            "Cortar un envío lo apaga sin eliminarlo. Cortar una clave la quita. Anular el gesto lo deja todo como estaba.",
        ],
        Text::LostTitle => {
            ["Ce geste rend un envoi impossible", "This gesture makes a send impossible", "Este gesto hace imposible un envío"]
        }
        Text::LostInfo => [
            "L’envoi restera dans le projet, éteint. Il ne se rallumera pas tout seul.",
            "The send will stay in the project, turned off. It will not turn back on by itself.",
            "El envío se quedará en el proyecto, apagado. No se volverá a encender solo.",
        ],
        Text::LineSend => ["Envoi : %1 → %2 (%3)", "Send: %1 → %2 (%3)", "Envío: %1 → %2 (%3)"],
        Text::LineKey => ["Clé : %1 → %2, sur %3", "Key: %1 → %2, on %3", "Clave: %1 → %2, en %3"],
        Text::SendUnknown => {
            ["l'émetteur ou l'aux n'existe plus", "the sender or the aux no longer exists", "el emisor o el aux ya no existe"]
        }
        Text::SendNotAux => ["la cible n'est pas un aux", "the target is not an aux", "el destino no es un aux"],
        Text::SendSelf => {
            ["un objet ne s'envoie pas à lui-même", "an object does not send to itself", "un objeto no se envía a sí mismo"]
        }
        Text::SendDescends => [
            "cet aux ne peut pas envoyer dans un groupe de son niveau (boucle)",
            "this aux cannot send into a group at its own level (loop)",
            "este aux no puede enviar a un grupo de su nivel (bucle)",
        ],
        Text::SendStem => {
            ["un stem ou le Main ne peut pas envoyer", "a stem or the Main cannot send", "un stem o el Main no puede enviar"]
        }
        Text::SendAncestor => ["ce groupe contient l'aux", "this group contains the aux", "este grupo contiene el aux"],
        Text::SendOutOfStem => {
            ["l'aux appartient à un autre stem", "the aux belongs to another stem", "el aux pertenece a otro stem"]
        }
        Text::SendCycle => [
            "il boucle avec un autre envoi ou une clé",
            "it would loop with another send or key",
            "formaría un bucle con otro envío o una clave",
        ],
        Text::KeyAux => ["un aux ne peut pas être une source", "an aux cannot be a source", "un aux no puede ser una fuente"],
        Text::RetargetNoSend => ["cet envoi n'existe pas", "there is no such send", "ese envío no existe"],
        Text::RetargetExists => {
            ["un envoi vers cet aux existe déjà", "a send to this aux already exists", "ya existe un envío hacia este aux"]
        }
        Text::RetargetSame => ["il va déjà vers cet aux", "it already goes to this aux", "ya va hacia ese aux"],
        Text::StemChild => [
            "Un objet dans un groupe suit le stem de son groupe.",
            "An object in a group follows its group's stem.",
            "Un objeto dentro de un grupo sigue el stem de su grupo.",
        ],
        Text::StemPicture => ["Une image n'a pas de stem.", "A picture has no stem.", "Una imagen no tiene stem."],
        Text::SendPaste => [
            "Aucun des envois copiés ne peut aller sur cette sélection.",
            "None of the copied sends can go onto this selection.",
            "Ninguno de los envíos copiados puede ir en esta selección.",
        ],
        Text::AraSpeedCurve => [
            "Une source ARA exige une vitesse constante de 1 : elle ne va pas avec une courbe de vitesse.",
            "An ARA source needs a constant speed of 1: it does not go with a speed curve.",
            "Una fuente ARA exige una velocidad constante de 1: no es compatible con una curva de velocidad.",
        ],
        Text::InstrumentSound => [
            "Un groupe MIDI ne reçoit que des clips MIDI vides : un son ne peut pas y entrer.",
            "A MIDI group only takes empty MIDI clips: a sound cannot go in.",
            "Un grupo MIDI solo recibe clips MIDI vacíos: un sonido no puede entrar.",
        ],
        Text::InstrumentAux => [
            "Un groupe MIDI ne reçoit que des clips MIDI vides : un objet aux ne peut pas y entrer.",
            "A MIDI group only takes empty MIDI clips: an aux object cannot go in.",
            "Un grupo MIDI solo recibe clips MIDI vacíos: un objeto aux no puede entrar.",
        ],
        Text::InstrumentBelow => [
            "Dans un groupe MIDI, seul le groupe du haut porte des instruments : ce clip ou ce groupe a ou recevrait le sien.",
            "In a MIDI group, only the top group carries instruments: this clip or group has, or would get, its own.",
            "En un grupo MIDI, solo el grupo superior lleva instrumentos: este clip o grupo tiene, o recibiría, el suyo.",
        ],
        Text::InstrumentConsolidated => [
            "Un objet consolidé est un son : il ne peut ni entrer dans un groupe MIDI, ni devenir MIDI.",
            "A consolidated object is a sound: it can neither go into a MIDI group nor become MIDI.",
            "Un objeto consolidado es un sonido: no puede entrar en un grupo MIDI ni volverse MIDI.",
        ],
        Text::InstrumentAbove => [
            "Ce groupe est dans un groupe MIDI : l'instrument se pose sur le groupe du haut.",
            "This group is inside a MIDI group: the instrument goes on the top group.",
            "Este grupo está dentro de un grupo MIDI: el instrumento va en el grupo superior.",
        ],
        Text::RefusalTitle => ["Geste refusé", "Gesture refused", "Gesto rechazado"],
        Text::AlreadyOpen => ["Fichier déjà ouvert", "File Already Open", "Archivo ya abierto"],
        Text::AlreadyOpenInfo => [
            "Ce fichier est déjà ouvert dans un autre onglet.",
            "This file is already open in another tab.",
            "Este archivo ya está abierto en otra pestaña.",
        ],
    };
    let text = match language {
        "fr" => fr,
        "es" => es,
        _ => en,
    };
    // Morceau par morceau : une valeur qui contient « %2 » reste ce qu'elle est.
    let mut parts = text.split('%');
    let mut out = parts.next().unwrap_or("").to_owned();
    for part in parts {
        let value = part.chars().next().and_then(|c| c.to_digit(10)).and_then(|n| values.get(n as usize - 1));
        match value {
            Some(v) => (out.push_str(v), out.push_str(&part[1..])),
            None => (out.push('%'), out.push_str(part)),
        };
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_first_one_we_speak() {
        let pick = |l: &[&str]| among(&l.iter().map(|s| s.to_string()).collect::<Vec<_>>());
        assert_eq!(pick(&["de-DE", "es-419", "fr"]), "es");
        assert_eq!(pick(&["fr_FR.UTF-8"]), "fr");
        assert_eq!(pick(&["C.UTF-8"]), "en");
        assert_eq!(pick(&["fra"]), "en");
    }

    /// Les mêmes textes que l'app Swift, relus dans son catalogue.
    #[test]
    fn the_words_are_those_of_the_catalogue() {
        let file = concat!(env!("CARGO_MANIFEST_DIR"), "/../../objekat/Resources/Localizable.xcstrings");
        let all: serde_json::Value = serde_json::from_slice(&std::fs::read(file).unwrap()).unwrap();
        let texts = [
            (Text::Untitled, "project.untitled"),
            (Text::ExportName, "export.defaultName"),
            (Text::ExportReplaceTitle, "export.overwrite.title"),
            (Text::ExportReplaceInfo, "export.overwrite.info"),
            (Text::ExportMissingOne, "export.missing.title.one"),
            (Text::ExportMissingMany, "export.missing.title.other"),
            (Text::ExportMissingInfo, "export.missing.info"),
            (Text::ExportFolderTitle, "export.error.folder.title"),
            (Text::ExportFolderInfo, "export.error.folder.info"),
            (Text::SaveFailed, "tabs.saveTab.failed.title"),
            (Text::SaveFailedWhy, "project.saveFailed.info"),
            (Text::FolderMissing, "project.folder.missing.info"),
            (Text::NewerTitle, "project.newerFormat.title"),
            (Text::NewerInfo, "project.newerFormat.info"),
            (Text::NewerNoOverwrite, "project.newerFormat.noOverwrite"),
            (Text::SendsTitle, "load.sends57.title"),
            (Text::SendsInfo, "load.sends57.info"),
            (Text::StemTitle, "stem.choose.title"),
            (Text::StemInfo, "stem.choose.info"),
            (Text::JoinTitle, "timejoin.question.title"),
            (Text::JoinInfo, "timejoin.question.info"),
            (Text::LoopTitle, "routes.loop.title"),
            (Text::LoopInfo, "routes.loop.info"),
            (Text::LostTitle, "routes.lost.title"),
            (Text::LostInfo, "routes.lost.info"),
            (Text::LineSend, "routes.line.send"),
            (Text::LineKey, "routes.line.key"),
            (Text::SendUnknown, "send.reason.unknown"),
            (Text::SendNotAux, "send.reason.hostNotAux"),
            (Text::SendSelf, "send.reason.selfSource"),
            (Text::SendDescends, "send.reason.auxDescends"),
            (Text::SendStem, "send.reason.stemSource"),
            (Text::SendAncestor, "send.reason.ancestorSource"),
            (Text::SendOutOfStem, "send.reason.outOfStem"),
            (Text::SendCycle, "send.reason.cycle"),
            (Text::KeyAux, "plugin.sidechain.reason.auxSource"),
            (Text::RetargetNoSend, "send.retarget.noSend"),
            (Text::RetargetExists, "send.retarget.exists"),
            (Text::RetargetSame, "send.retarget.same"),
            (Text::StemChild, "refusal.stem.child"),
            (Text::StemPicture, "refusal.stem.picture"),
            (Text::SendPaste, "refusal.sendPaste"),
            (Text::RefusalTitle, "refusal.title"),
            (Text::AraSpeedCurve, "ara.refusal.speedCurve"),
        ];
        for (text, key) in texts {
            for language in SUPPORTED {
                let there = all["strings"][key]["localizations"][language]["stringUnit"]["value"].as_str().unwrap();
                let there = there
                    .replace("%1$@", "%1")
                    .replace("%2$@", "%2")
                    .replace("%3$@", "%3")
                    .replace("%@", "%1")
                    .replace("%d", "%1");
                assert_eq!(say(language, text, &["%1", "%2", "%3"]), there, "{key} {language}");
            }
        }
    }

    #[test]
    fn the_argument_wins_when_we_speak_it() {
        let with = |a: &str| current(&Arguments::new([a.to_string()]));
        assert_eq!(with("--language=es"), "es");
        assert!(SUPPORTED.contains(&with("--language=xx")));
    }
}
