//! Portée, boucles et rangs : la même table de cas que l'app Swift, `tools/fixtures/bridge_scope_cases.json`.

use objekat_edition::routes::{Element, Monde, Raison, Route, Sorte};
use objekat_modele::Id;
use serde_json::{Map, Value, json};
use std::collections::HashMap;

#[derive(Default)]
struct Noms(HashMap<String, Id>);

impl Noms {
    fn id(&mut self, nom: &Value) -> Id {
        let n = self.0.len() + 1;
        let neuf = || Id::parse(&format!("00000000-0000-4000-8000-{n:012x}")).unwrap();
        *self.0.entry(nom.as_str().unwrap().into()).or_insert_with(neuf)
    }
    fn nom(&self, id: Id) -> String {
        self.0.iter().find(|(_, i)| **i == id).unwrap().0.clone()
    }
    fn nommer(&self, t: impl Iterator<Item = (Id, i64)>) -> Value {
        t.map(|(id, n)| (self.nom(id), json!(n))).collect::<Map<_, _>>().into()
    }
}

fn sorte(mot: &Value) -> Sorte {
    match mot.as_str().unwrap() {
        "object" => Sorte::Son,
        "group" => Sorte::Groupe,
        "aux" => Sorte::Aux,
        "stem" => Sorte::Stem,
        _ => Sorte::Main,
    }
}

fn liste(v: &Value) -> &[Value] {
    v.as_array().map_or(&[], |v| v)
}

#[test]
fn the_case_table_of_the_bridge() {
    let fichier = concat!(env!("CARGO_MANIFEST_DIR"), "/../../tools/fixtures/bridge_scope_cases.json");
    let table: Value = serde_json::from_slice(&std::fs::read(fichier).unwrap()).unwrap();
    assert!(liste(&table["cases"]).len() > 50);
    for cas in liste(&table["cases"]) {
        let (ou, mut noms) = (&cas["name"], Noms::default());
        let elements: Vec<Element> = liste(&cas["nodes"])
            .iter()
            .map(|n| Element {
                id: noms.id(&n["id"]),
                sorte: sorte(&n["kind"]),
                parent: n["parent"].is_string().then(|| noms.id(&n["parent"])),
                stem: n["stem"].is_string().then(|| noms.id(&n["stem"])),
            })
            .collect();
        let routes: Vec<Route> = liste(&cas["routes"])
            .iter()
            .map(|r| Route {
                source: noms.id(&r["source"]),
                hote: noms.id(&r["host"]),
                plugin: (r["consumer"]["kind"] == "sidechain").then(|| noms.id(&r["consumer"]["id"])),
            })
            .collect();
        let (monde, attendu) = (Monde::decrit(&elements), &cas["expect"]);
        let plan = monde.plan(&routes);
        let refus: Map<String, Value> = plan.refus.iter().map(|(i, r)| (i.to_string(), r.mot().into())).collect();
        assert_eq!(Value::from(refus), attendu["refused"], "{ou}");

        let rangs = plan.rangs(&routes);
        let du_genre = |garde: &dyn Fn(&Element) -> bool| {
            let garde = |id: &Id| elements.iter().any(|e| e.id == *id && garde(e));
            noms.nommer(rangs.unites.iter().filter(|(id, _)| garde(id)).map(|(id, r)| (*id, *r)))
        };
        let haut = |e: &Element| e.parent.is_none() && !matches!(e.sorte, Sorte::Stem | Sorte::Main);
        assert_eq!(du_genre(&|e| haut(e) && e.sorte != Sorte::Aux), attendu["rootRanks"], "{ou}");
        assert_eq!(du_genre(&|e| haut(e) && e.sorte == Sorte::Aux), attendu["auxRanks"], "{ou}");
        assert_eq!(du_genre(&|e| e.parent.is_some()), attendu["innerRanks"], "{ou}");
        assert_eq!(du_genre(&|e| e.sorte == Sorte::Stem), attendu["stemRanks"], "{ou}");
        let lecteurs: Map<String, Value> = rangs.lecteurs.iter().map(|(i, r)| (i.to_string(), json!(r))).collect();
        assert_eq!(Value::from(lecteurs), attendu["readerRanks"], "{ou}");
        assert_eq!(noms.nommer(rangs.prises.iter().map(|(id, r)| (*id, *r))), attendu["taps"], "{ou}");
        let admis: Vec<usize> =
            (0..routes.len()).filter(|i| routes[*i].plugin.is_none() && !plan.refus.contains_key(i)).collect();
        assert_eq!(json!(admis), attendu["sendRoutes"], "{ou}");

        // La règle par couple dit ce que dit le plan, les boucles à part.
        for (i, r) in routes.iter().enumerate().filter(|(_, r)| r.plugin.is_none()) {
            let prevu = plan.refus.get(&i).copied().filter(|r| *r != Raison::Boucle);
            assert_eq!(monde.refus_d_envoi(r.source, r.hote), prevu, "{ou}, {i}");
        }
        for q in liste(&cas["sendCandidates"]) {
            let source = noms.id(&q["sender"]);
            let vu: Map<String, Value> = elements
                .iter()
                .filter(|e| e.sorte == Sorte::Aux)
                .map(|e| (noms.nom(e.id), json!(plan.essayer(&Route { source, hote: e.id, plugin: None }).map(Raison::mot))))
                .collect();
            assert_eq!(Value::from(vu), q["expect"], "{ou}, {}", q["sender"]);
        }
        for q in liste(&cas["candidates"]) {
            let (hote, mut autres) = (noms.id(&q["host"]), routes.clone());
            if let Some(i) = q["replacing"].as_u64() {
                autres.remove(i as usize);
            }
            let plan = monde.plan(&autres);
            let vu: Map<String, Value> = elements
                .iter()
                .filter(|e| e.id != hote)
                .map(|e| {
                    (noms.nom(e.id), json!(plan.essayer(&Route { source: e.id, hote, plugin: Some(hote) }).map(Raison::mot)))
                })
                .collect();
            assert_eq!(Value::from(vu), q["expect"], "{ou}, {}", q["host"]);
        }
    }
}

/// Les aux de son niveau d'abord, puis ceux de son stem, puis ceux du Main.
#[test]
fn auxes_are_offered_from_the_nearest() {
    let mut noms = Noms::default();
    let e = |noms: &mut Noms, nom: &str, sorte, parent: Option<&str>, stem: Option<&str>| Element {
        id: noms.id(&nom.into()),
        sorte,
        parent: parent.map(|p| noms.id(&p.into())),
        stem: stem.map(|s| noms.id(&s.into())),
    };
    let tous = [
        e(&mut noms, "son", Sorte::Son, None, Some("stem")),
        e(&mut noms, "aux", Sorte::Aux, None, Some("stem")),
        e(&mut noms, "groupe", Sorte::Groupe, None, Some("stem")),
        e(&mut noms, "aux du groupe", Sorte::Aux, Some("groupe"), None),
        e(&mut noms, "enfant", Sorte::Son, Some("groupe"), None),
        e(&mut noms, "aux du main", Sorte::Aux, None, None),
        e(&mut noms, "main", Sorte::Main, None, None),
        e(&mut noms, "stem", Sorte::Stem, None, None),
    ];
    let monde = Monde::decrit(&tous);
    let mut distances =
        |de: &str| ["aux", "aux du groupe", "aux du main"].map(|a| monde.distance(noms.id(&de.into()), noms.id(&a.into())));
    assert_eq!(distances("son"), [0, 1, 2]);
    assert_eq!(distances("enfant"), [1, 0, 2]);
}
