// Les plugins de l'app, un par identifiant du modèle. Inclus par OBJRustEngine.mm, après player.h. Tout vit sur le fil principal, sauf `Held::dirty`.
// L'INSTANCE fait foi de ses réglages, pas le document : une main dans la fenêtre d'un plugin n'écrit rien dans le modèle. Un état ne lui est donc
// donné que sur demande (création, annulation, préréglage), jamais parce qu'un document le porte.
#pragma once

struct Held : juce::AudioProcessorListener {
    struct Param { juce::String name, id; float lo = 0, hi = 1; int index = 0; juce::Identifier prop; float def = 0; int slot = -1; };      // index : -1 dry, -2 wet, -3 une propriété de l'arbre ; slot : son rang dans un effet interne
    juce::String key, owner, identifier, format, name; bool instrument = false, internal = false, watched = false; int lag = 0, rank = 0; double laid = 0;
    juce::ValueTree tree;                                     // l'arbre PLUGIN tel que Tracktion l'écrit : le dernier état donné ou lu
    const Effect::Kind* effect = nullptr;                     // un effet interne qui a son instance ; ses réglages sont ceux de l'arbre
    std::shared_ptr<juce::AudioPluginInstance> p; std::shared_ptr<std::array<float, 4>> last; int serial = 0;
    juce::var born;                                           // sa largeur quand personne ne l'a choisie
    juce::String error, xml; std::vector<Param> params;
    double unsure = 0; std::atomic<bool> dirty { true }, turned { false }, reshaped { false }, hand { false }, moved { false }, stirred { false }; std::atomic<int> grabbed { -1 };      // grabbed : le réglage que la main vient de saisir
    juce::String group; juce::MemoryBlock base, seen; std::vector<float> was; bool shaky = false; long pushes = 0;      // un FX link : l'état connu de tous, et un plugin qui ne rend jamais deux fois le même
    std::function<void (int event, int parameter)> told; std::atomic<bool> heard { false };      // une main dans la fenêtre du plugin, telle qu'il la dit (OBJPluginHand.h) ; `told` est posé une fois, avant `heard`, et n'en bouge plus
    std::shared_ptr<Hosts::Ticket> opening; Hosts* pool = nullptr; int retry = 0; bool near = false, stopped = false; double openingSince = 0;      // une ouverture dans un hôte ; near : trop près d'une écoute pour y retourner ; stopped : son hôte n'en a pas voulu
    double until = 0; juce::String tag;                       // en réserve : jusqu'à quand, ou pour quel onglet
    void audioProcessorParameterChanged (juce::AudioProcessor*, int i, float) override { dirty.store (true); turned.store (true); moved.store (true); stirred.store (true); if (watched) grabbed.store (i); if (heard) told (2, i); }
    void audioProcessorChanged (juce::AudioProcessor*, const ChangeDetails& d) override { dirty.store (true); reshaped.store (true); moved.store (true); stirred.store (true); if (heard && (d.programChanged || d.nonParameterStateChanged)) told (3, -1); }
    void audioProcessorParameterChangeGestureBegin (juce::AudioProcessor*, int i) override { hand.store (true); grabbed.store (i); if (heard) told (0, i); }
    void audioProcessorParameterChangeGestureEnd (juce::AudioProcessor*, int i) override { if (heard) told (1, i); }
    Remote* away() const { return dynamic_cast<Remote*> (p.get()); }
    ~Held() override { if (opening) pool->drop (*opening); if (p) p->removeListener (this); }
    juce::MemoryBlock chunk() const { juce::MemoryBlock m; if (p) p->getStateInformation (m); return m; }
};

struct Rack {
    using Ref = std::shared_ptr<Held>;
    static constexpr double kKeepMs = 20000;                  // comme la consigne du moteur actuel
    juce::AudioPluginFormatManager& fm; juce::KnownPluginList& known; double sr = 48000; int block = 512, serials = 0, ranks = 0;
    std::map<juce::String, Ref> all; std::vector<Ref> shelf; juce::String tag;
    std::set<juce::String> gone, missed;                      // les clés retirées et jamais redéclarées ; celles qu'un document en retard a demandées sans les avoir
    long reused = 0, opened = 0, closed = 0, carried = 0; double worstOpen = 0, worstClose = 0, worstState = 0;
    std::function<Hosts* (const Held&)> away;               // dans quels hôtes ouvrir celui-ci ; aucun : ici
    std::function<void (const juce::String&)> leaving;       // l'instance de cette clé s'en va : sa fenêtre se ferme avant
    Rack (juce::AudioPluginFormatManager& f, juce::KnownPluginList& k) : fm (f), known (k) {}

    static double nowMs() { return juce::Time::getMillisecondCounterHiRes(); }
    Ref find (const juce::String& key) const { auto it = all.find (key); return it == all.end() ? nullptr : it->second; }

    // ---- ce que porte l'arbre
    static juce::ValueTree parse (const juce::String& xml) { if (xml.isEmpty()) return {}; auto e = juce::parseXML (xml); auto t = e ? juce::ValueTree::fromXml (*e) : juce::ValueTree(); return t.hasType ("PLUGIN") ? t : juce::ValueTree(); }
    // Les courbes et les clés sont au modèle : jamais dans un état.
    static void strip (juce::ValueTree& t) {
        for (int i = t.getNumChildren(); --i >= 0;) { auto c = t.getChild (i); if (c.hasType ("AUTOMATIONCURVE") || c.hasType ("SIDECHAINCONNECTIONS")) t.removeChild (i, nullptr); else strip (c); }
        for (const char* n : { "sidechainSourceID", "objBridgeRank", "sidechainTrigger" }) t.removeProperty (n, nullptr);
    }
    PluginDef def (const Held& h) const {
        PluginDef d { h.identifier, h.tree["state"].toString(), h.name, h.instrument }; d.uid = h.key;
        if (auto* m = h.tree["layout"].getBinaryData()) d.layout = m->toBase64Encoding();
        d.hash = h.tree["uniqueId"].toString().getHexValue32(); d.oldHash = h.tree["uid"].toString().getHexValue32(); d.program = h.tree["programNum"];
        if (h.format == "VST3" && h.tree.hasProperty ("name")) d.name = h.tree["name"].toString();
        return d;
    }
    // Un plugin posé pour la première fois : sa description exacte, demandée au format (sans l'ouvrir).
    juce::ValueTree describe (const juce::String& identifier, const juce::String& format, const juce::String& name) {
        if (format == "TracktionInternal") { juce::ValueTree t ("PLUGIN"); t.setProperty ("type", identifier, nullptr); return t; }
        if (format == "VST3" && ! juce::File (identifier).exists()) return {};
        juce::PluginDescription d; d.name = name; d.fileOrIdentifier = identifier; d.pluginFormatName = format;
        for (auto* f : fm.getFormats()) if (f->getName() == format) {
            juce::OwnedArray<juce::PluginDescription> types; f->findAllTypesForFile (types, format == "AudioUnit" && ! identifier.startsWith ("AudioUnit:") ? "AudioUnit:" + identifier : identifier);
            if (! types.isEmpty()) { d = *types[0]; for (auto* t : types) if (t->name == name) { d = *t; break; } }
        }
        juce::ValueTree t ("PLUGIN");
        for (auto& [n, v] : std::initializer_list<std::pair<const char*, juce::String>> { { "type", "vst" }, { "uniqueId", juce::String::toHexString (d.uniqueId) }, { "uid", juce::String::toHexString (d.deprecatedUid) }, { "filename", d.fileOrIdentifier }, { "name", d.name }, { "manufacturer", d.manufacturerName } }) t.setProperty (n, v, nullptr);
        return t;
    }

    // ---- les réglages
    static void list (Held& h) {
        h.params.clear(); auto prop = [&] (const char* name, const char* id, const char* p, float lo, float hi, float def, int index = -3) { h.params.push_back ({ name, id, lo, hi, index, p, def }); };
        if (h.effect) { for (size_t i = 0; i < h.effect->knobs.size(); ++i) if (const auto& k = h.effect->knobs[i]; k.id[0]) { prop (k.name, k.id, k.prop, k.lo, k.hi, k.def); h.params.back().slot = (int) i; } return; }
        if (h.internal) {
            if (h.identifier == "compressor") { prop ("Threshold", "threshold", "threshold", 0.01f, 1, juce::Decibels::decibelsToGain (-6.0f)); prop ("Ratio", "ratio", "ratio", 0, 0.95f, 0.5f); prop ("Attack", "attack", "attack", 0.3f, 200, 100);
                prop ("Release", "release", "release", 10, 300, 100); prop ("Output gain", "output gain", "outputDb", -10, 24, 0); prop ("Sidechain gain", "input gain", "inputDb", -24, 24, 0); }
            else if (h.identifier == "objGainStage" || h.identifier == "objGainPanMute") { prop ("Gain", "gain", "gainDb", -24, 24, 0); prop ("Pan", "pan", "pan", -1, 1, 0); prop ("Mute", "mute", "muted", 0, 1, 0); }
            return;
        }
        if (! h.p) return;
        prop ("Dry Level", "dry level", "dry", 0, 1, 0, -1); prop ("Wet Level", "wet level", "wet", 0, 1, 1, -2);
        std::map<juce::String, int> seen; const auto& q = h.p->getParameters();
        for (int i = 0; i < q.size(); ++i) if (q[i]->isAutomatable()) { auto n = q[i]->getName (1024); if (n.isEmpty()) n = "Unnamed"; if (const int k = ++seen[n]; k > 1) n << " (" << k << ")"; h.params.push_back ({ n, juce::String (i), 0, 1, i, {}, 0 }); }
    }
    static juce::AudioProcessorParameter* live (const Held& h, const Held::Param& a) { return a.index >= 0 && h.p ? h.p->getParameters()[a.index] : nullptr; }
    static float value (const Held& h, const Held::Param& a) { if (auto* q = live (h, a)) return q->getValue(); return a.index >= 0 ? 0.0f : (float) (double) h.tree.getProperty (a.prop, a.def); }
    static juce::String text (const Held& h, const Held::Param& a) { return text (h, a, value (h, a)); }
    static juce::String text (const Held& h, const Held::Param& a, float v) {
        if (auto* q = live (h, a)) return q->getCurrentValueAsText();
        if (a.slot >= 0) return Effect::text (h.effect->knobs[(size_t) a.slot], v);
        using D = juce::Decibels;
        if (a.index != -3) return D::toString (D::gainToDecibels (v), 1);
        if (a.id == "threshold") return D::toString (D::gainToDecibels (v)); if (a.id == "ratio") return (v > 0.001f ? juce::String (1 / v, 2) : juce::String ("INF")) + " : 1";
        if (a.id == "attack" || a.id == "release") return juce::String (v, 1) + " ms"; if (a.id == "gain") return D::toString (v, 1, -96.0f);
        if (a.id == "pan") return std::abs (v) < 0.001f ? juce::String ("Centre") : v < 0 ? juce::String (v, 3) + " Left" : "+" + juce::String (v, 3) + " Right";
        if (a.id == "mute") return v >= 0.5f ? "Muted" : "On"; return D::toString (v);
    }
    // Vrai : l'engin ne peut l'entendre que par un nouveau document (un réglage qui n'est pas celui d'une instance).
    static bool set (Held& h, int index, float v) {
        if (index < 0 || index >= (int) h.params.size()) return false;
        const auto& a = h.params[(size_t) index]; v = juce::jlimit (a.lo, a.hi, v); h.dirty.store (true); h.turned.store (true); h.stirred.store (true);
        if (auto* q = live (h, a)) { if (q->getValue() != v) q->setValue (v); return false; }
        if (value (h, a) == v) return false; h.tree.setProperty (a.prop, v, nullptr); if (h.effect) { lay (h); return false; } return true;
    }

    // ---- l'instance
    static juce::String laid (const Held& h) { return Effect::pack (*h.effect, [&] (const char* n) { return h.tree[n].toString(); }); }
    static void lay (Held& h) { if (h.p) static_cast<Effect*> (h.p.get())->lay (laid (h)); }
    // Une instance neuve, à personne encore. Le fichier a changé de place depuis : le même plugin, par son nom, comme Tracktion.
    std::unique_ptr<juce::AudioPluginInstance> make (const PluginDef& d, double rate, int n, juce::String& err, Transport& clock, bool offline) {
        auto p = openInstance (fm, d, rate, n, err, clock, offline); const juce::String format = d.identifier.endsWith (".vst3") ? "VST3" : "AudioUnit";
        if (! p) for (auto& e : elsewhere (d)) { juce::String no; if ((p = openInstance (fm, e, rate, n, no, clock, offline))) break; }
        return p;
    }
    std::vector<PluginDef> elsewhere (const PluginDef& d) const {
        std::vector<PluginDef> out; if (Effect::kind (d.identifier)) return out; const juce::String format = d.identifier.endsWith (".vst3") ? "VST3" : "AudioUnit";
        for (auto& k : known.getTypes()) if (k.pluginFormatName == format && k.fileOrIdentifier != d.identifier && (k.name == d.name || (d.hash != 0 && k.uniqueId == d.hash))) { auto e = d; e.identifier = k.fileOrIdentifier; e.name = k.name; e.hash = k.uniqueId; out.push_back (std::move (e)); }
        return out;
    }
    // Dans un hôte, l'ouverture continue sans nous : `wait`, le temps qu'on lui laisse avant de rendre la main.
    void open (Held& h, double wait = 0) {
        if (h.p || (h.internal && ! h.effect) || h.error.isNotEmpty()) return;
        if (! h.opening) if (auto* to = away && ! h.effect ? away (h) : nullptr) { h.pool = to; h.retry = 0; h.openingSince = nowMs(); h.opening = to->begin (def (h)); }
        if (h.opening) { for (const double end = nowMs() + wait; ! arrive (h) && nowMs() < end;) juce::Thread::sleep (2); return; }
        const double t = nowMs(); auto d = def (h); if (h.effect) d.state = laid (h); juce::String err; auto p = make (d, sr, block, err, gTransport, false);
        if (! p) { h.error = err.isEmpty() ? "ERROR! - This plugin couldn't be loaded!" : err; return; }
        settle (h, std::move (p), t);
    }
    // Vrai : l'ouverture est finie, bien ou mal.
    bool arrive (Held& h) {
        if (! h.opening) return true;
        std::unique_ptr<Remote> r; juce::String err; const auto s = h.pool->poll (*h.opening, r, err); if (s == Hosts::Waiting) return false;
        h.opening.reset();
        if (s == Hosts::Ready) { settle (h, std::move (r), h.openingSince); return true; }
        h.stopped = err == Hosts::kStopped || err == Hosts::kCrashes;
        if (const auto l = elsewhere (def (h)); ! h.stopped && h.retry < (int) l.size()) { h.opening = h.pool->begin (l[(size_t) h.retry++]); return false; }
        h.error = err; return true;
    }
    // Celles qui sont arrivées depuis la dernière fois.
    int arrivals() { int n = 0; for (auto& e : all) if (e.second->opening) n += arrive (*e.second); return n; }
    void settle (Held& h, std::unique_ptr<juce::AudioPluginInstance> p, double t) {
        h.serial = serials++; h.last = std::make_shared<std::array<float, 4>>(); h.last->fill (NAN);
        // Une instance qui s'en va emporte les notes qu'elle tenait.
        auto one = std::shared_ptr<juce::AudioPluginInstance> (std::move (p));
        h.p = std::shared_ptr<juce::AudioPluginInstance> (one.get(), [one, serial = h.serial] (auto*) mutable { letGo (serial); one.reset(); });
        if (h.effect) h.born = juce::var(); else if (! h.tree.hasProperty ("layout")) h.born = widths (h.p->getBusesLayout()); else if (h.born.isVoid()) h.born = juce::var();
        h.p->addListener (&h); h.dirty.store (true); h.reshaped.store (false); h.lag = h.p->getLatencySamples(); list (h); ++opened; worstOpen = std::max (worstOpen, nowMs() - t);
        if (h.away() && ((int) sr != h.away()->rate.load() || block != h.away()->size.load())) h.p->prepareToPlay (sr, block);      // la carte a changé pendant qu'il s'ouvrait
        if (h.group.isNotEmpty()) seed (h);
    }
    // Dans l'ordre où le projet les déclare : une clé est tirée au hasard, et certains synthés (celui d'Apple) ne sonnent pas pareil premiers ou suivants.
    Ref next() const { Ref r; for (auto& [k, h] : all) if ((! h->internal || h->effect) && ! h->p && ! h->opening && h->error.isEmpty() && (! r || h->rank < r->rank)) r = h; return r; }
    // Une autre carte : même instances, autre fréquence ou autre bloc. Plus personne ne les joue à cet instant.
    void prepare (double rate, int n, bool anyway) { if (! anyway && rate == sr && n == block) return; sr = rate; block = n; if (gAway) gAway->retune (rate, n); auto again = [&] (Held& h) { if (h.p) { h.p->releaseResources(); h.p->setRateAndBufferSizeDetails (sr, block); h.p->prepareToPlay (sr, block); h.p->reset(); h.last->fill (NAN); } }; for (auto& e : all) again (*e.second); for (auto& h : shelf) again (*h); }

    // Ce que le graphe demande. `id` porte un « + » quand un projet abîmé nomme deux fois le même plugin : chacun son instance.
    Ref lend (const PluginDef& d, const juce::String& id) {
        // Un document traduit pendant qu'on retirait le plugin le nomme encore. L'instance rangée continue de jouer, à personne. Partie
        // ailleurs, on s'en passe : en ouvrir une neuve la mettrait aux réglages d'usine, aucun document ne portant d'état.
        if (gone.count (id) > 0 && ! find (id)) {
            for (auto it = shelf.rbegin(); it != shelf.rend(); ++it) if ((*it)->key == id && (*it)->p) return *it;
            missed.insert (id); return nullptr;
        }
        auto h = find (id); if (auto o = h ? nullptr : find (d.uid)) { hold (id, o->owner, o->identifier, o->format, o->name, state (*o, true, false), o->instrument); h = find (id); }
        if (! h && Effect::kind (d.identifier)) {               // un effet interne : ses réglages sont des propriétés, pas un bloc opaque
            juce::ValueTree t ("PLUGIN"); t.setProperty ("type", d.identifier, nullptr);
            for (auto& kv : juce::StringArray::fromTokens (d.state, ";", "")) if (kv.contains ("=")) t.setProperty (juce::Identifier (kv.upToFirstOccurrenceOf ("=", false, false)), kv.fromFirstOccurrenceOf ("=", false, false), nullptr);
            hold (id, {}, d.identifier, "TracktionInternal", d.name, t.toXmlString(), d.instrument); h = find (id);
        }
        if (! h) { juce::ValueTree t ("PLUGIN"); juce::MemoryBlock mb; t.setProperty ("type", "vst", nullptr); t.setProperty ("name", d.name, nullptr); t.setProperty ("state", d.state, nullptr); t.setProperty ("programNum", d.program, nullptr);
            t.setProperty ("uniqueId", juce::String::toHexString (d.hash), nullptr); t.setProperty ("uid", juce::String::toHexString (d.oldHash), nullptr); if (mb.fromBase64Encoding (d.layout) && mb.getSize() > 0) t.setProperty ("layout", mb, nullptr);
            hold (id, {}, d.identifier, d.identifier.endsWith (".vst3") ? "VST3" : "AudioUnit", d.name, t.toXmlString(), d.instrument); h = find (id); }
        if (h) open (*h); return h;
    }

    // ---- son état
    static constexpr double kSettleMs = 500;
    static void read (Held& h) {
        if (! h.p || h.effect) return;
        auto m = h.chunk(); if (m.getSize() == 0) return;      // un plugin qui ne le rend pas (encore) : le dernier connu vaut mieux que rien
        auto& t = h.tree; const auto& d = h.p->getPluginDescription();
        t.setProperty ("manufacturer", d.manufacturerName, nullptr); t.setProperty ("name", d.name, nullptr); if (! t.hasProperty ("filename")) t.setProperty ("filename", d.fileOrIdentifier, nullptr);
        if (h.p->getNumPrograms() > 0) t.setProperty ("programNum", h.p->getCurrentProgram(), nullptr);
        t.setProperty ("state", m.toBase64Encoding(), nullptr); t.setProperty ("layout", widths (h.p->getBusesLayout()), nullptr);
    }
    static juce::MemoryBlock widths (const juce::AudioProcessor::BusesLayout& l) {
        juce::ValueTree v ("LAYOUT");
        for (bool in : { true, false }) { juce::ValueTree s (in ? "INPUTS" : "OUTPUTS"); const auto& b = in ? l.inputBuses : l.outputBuses; for (int i = 0; i < b.size(); ++i) { juce::ValueTree e ("BUS"); e.setProperty ("index", i, nullptr); e.setProperty ("layout", b.getReference (i).isDisabled() ? juce::String ("disabled") : b.getReference (i).getSpeakerArrangementAsString(), nullptr); s.addChild (e, -1, nullptr); } if (s.getNumChildren() > 0) v.addChild (s, -1, nullptr); }
        juce::MemoryBlock mb; if (v.getNumChildren() == 0) return mb; { juce::MemoryOutputStream o (mb, false); v.writeToStream (o); } return mb;
    }
    juce::String state (Held& h, bool cached, bool windowOpen) {
        const double t = nowMs();
        // Un AudioUnit prend une valeur à son heure : ce qu'on lit juste après un réglage peut dater d'avant lui. On le relit donc une fois, plus tard.
        if (h.turned.exchange (false)) h.unsure = t + kSettleMs;
        if (cached && ! windowOpen && h.xml.isNotEmpty() && ! h.dirty.load() && h.unsure == 0) return h.xml;
        if (t >= h.unsure) h.unsure = 0;
        h.dirty.store (false); read (h); auto copy = h.tree.createCopy(); strip (copy); h.xml = copy.toXmlString(); worstState = std::max (worstState, nowMs() - t); return h.xml;
    }
    // Rend vrai si l'instance a été changée : une autre largeur se prend à l'ouverture, jamais en jouant.
    static bool sameWidth (const Held& h, const juce::ValueTree& t) { const auto now = juce::var (widths (h.p->getBusesLayout())); return now == (t.hasProperty ("layout") ? t["layout"] : h.born); }
    bool apply (Held& h, juce::ValueTree t) {
        strip (t); h.xml.clear(); h.dirty.store (true);
        if (! h.p) { if (h.opening) { h.pool->drop (*h.opening); h.opening.reset(); } h.error.clear(); h.stopped = false; h.tree = t; return false; }
        if (h.effect) { h.tree = t; lay (h); return false; }
        const bool same = sameWidth (h, t); juce::MemoryBlock want; const bool has = want.fromBase64Encoding (t["state"].toString()) && want.getSize() > 0;
        if (! has) t.setProperty ("state", h.tree["state"], nullptr);
        h.tree = t; if (! same) { reopen (h); return true; }
        if (has && h.chunk() != want) { if (t.hasProperty ("programNum")) setProgram (*h.p, t["programNum"]); h.p->setStateInformation (want.getData(), (int) want.getSize()); }
        return false;
    }
    void reopen (Held& h, double wait = 3000) { if (leaving) leaving (h.key); if (h.opening) { h.pool->drop (*h.opening); h.opening.reset(); } if (h.p) { h.p->removeListener (&h); bin (h); } h.error.clear(); h.stopped = false; open (h, wait); }
    // L'instance d'avant joue peut-être encore : elle attend comme les autres, sans pouvoir resservir.
    void bin (Held& h) { auto g = std::make_shared<Held>(); g->p = std::move (h.p); h.p.reset(); g->last = h.last; g->until = 0; shelf.push_back (g); }

    // ---- qui est là
    Ref take (const juce::String& key, const juce::String& identifier, const juce::ValueTree& wanted) {
        auto fits = [&] (const Ref& h) { return h->p && (away && away (*h)) == (h->away() != nullptr) && h->key.isNotEmpty() && h->identifier == identifier && wanted["state"].toString().isNotEmpty() && sameWidth (*h, wanted); };
        auto best = std::find_if (shelf.begin(), shelf.end(), [&] (auto& h) { return fits (h) && h->key == key; });
        if (best == shelf.end()) best = std::find_if (shelf.begin(), shelf.end(), [&] (auto& h) { return fits (h) && h->tree["state"] == wanted["state"]; });
        if (best == shelf.end()) return nullptr; auto h = *best; shelf.erase (best); return h;
    }
    // Rend faux si le plugin est introuvable. Une clé déjà tenue et déclarée garde son instance ET ses réglages.
    bool hold (const juce::String& key, const juce::String& owner, const juce::String& identifier, const juce::String& format, const juce::String& name, const juce::String& xml, bool instrument, bool renew = false) {
        auto t = parse (xml);
        // Sans propriétaire : un document l'a ouverte avant qu'on la déclare, peut-être celui d'avant une réouverture, qui ne sait rien de ses
        // réglages. L'état donné ici fait alors foi.
        if (auto h = find (key)) { if (! renew && (h->owner.isNotEmpty() || ! t.isValid())) { h->owner = owner; h->instrument = instrument; return true; } park (key); }
        if (! t.isValid()) t = describe (identifier, format, name); if (! t.isValid()) return false;
        strip (t); auto h = take (key, identifier, t);
        if (h) { ++reused; apply (*h, t); if (h->instrument != instrument) h = nullptr; }
        if (! h) { h = std::make_shared<Held>(); h->tree = t; }
        h->key = key; h->owner = owner; h->identifier = identifier; h->format = format; h->name = name; h->instrument = instrument; h->internal = format == "TracktionInternal"; h->effect = h->internal ? Effect::kind (identifier) : nullptr; h->group.clear(); h->tag.clear();
        h->rank = ranks++; list (*h); all[key] = h; gone.erase (key); return true;
    }
    void park (const juce::String& key) {
        auto it = all.find (key); if (it == all.end()) return; if (leaving) leaving (key); auto h = it->second; all.erase (it); gone.insert (key); h->watched = false; park (key + "+"); h->owner.clear(); h->group.clear();
        if (! h->p) return;
        h->tag = tag; h->until = nowMs() + kKeepMs; shelf.push_back (h);
    }
    // Les instances laissées par un onglet : encore un temps, ou plus du tout.
    void let (const juce::String& t, double ms) { if (t.isNotEmpty()) for (auto& h : shelf) if (h->tag == t) { h->tag.clear(); h->until = nowMs() + ms; } }
    std::vector<juce::String> keysOf (const juce::String& owner) const { std::vector<juce::String> out; for (auto& [k, h] : all) if (h->owner == owner) out.push_back (k); return out; }
    // UNE instance par appel : un AudioUnit se ferme sur le fil principal, et lentement. Faux : plus rien à fermer.
    bool closeOne() {
        const double t = nowMs(); auto it = std::find_if (shelf.begin(), shelf.end(), [&] (auto& h) { return h->tag.isEmpty() && h->until <= t && (! h->p || h->p.use_count() == 1); });
        if (it == shelf.end()) return false; auto h = *it; shelf.erase (it); h.reset(); ++closed; worstClose = std::max (worstClose, nowMs() - t); return true;
    }

    // Ce que la traduction du document lit d'un plugin tenu ici : son état à lui, pas celui que le document porte. Sans le binaire, déjà dans l'instance.
    std::map<juce::String, juce::XmlElement> living() const {
        std::map<juce::String, juce::XmlElement> out;
        for (auto& [k, h] : all) { juce::XmlElement x ("PLUGIN"); for (int i = 0; i < h->tree.getNumProperties(); ++i) if (const auto n = h->tree.getPropertyName (i); n != juce::Identifier ("state") && n != juce::Identifier ("layout")) x.setAttribute (n, h->tree[n].toString()); out.emplace (k, std::move (x)); }
        return out;
    }

    // ---- les FX links : ce qu'une main change sur l'un va aux autres
    void seed (Held& h) { h.seen.reset(); h.base = h.chunk(); h.shaky = h.chunk() != h.base; h.hand.store (false); h.was = now (h); }
    static std::vector<float> now (const Held& h) { std::vector<float> v; if (h.p) for (auto* q : h.p->getParameters()) v.push_back (q->getValue()); return v; }
    // Le geste en cours, réglage par réglage ; `spread` dira le reste une fois la main posée.
    // Vrai si un réglage a changé : c'est elle, désormais, qui fait foi du lien, même si `spread` ne trouve plus rien à porter, et même SEULE dans son
    // bac : personne à qui le porter, mais la définition doit le savoir (28 décembre 2026).
    bool follow (Held& h, const std::set<int>& driven) {
        const double t = nowMs(); bool any = false; if (! h.p || ! h.moved.exchange (false) || t - h.laid < 300) return false; const auto& a = h.p->getParameters();
        for (auto& o : kin (h)) if (o->p) { const auto& b = o->p->getParameters(); for (int i = 0; i < std::min (a.size(), b.size()); ++i) if (a[i]->isAutomatable() && ! driven.count (i) && a[i]->getValue() != b[i]->getValue()) { b[i]->setValue (a[i]->getValue()); ++carried; any = true; o->dirty.store (true); o->laid = t; } }
        auto is = now (h); if (is.size() == h.was.size()) for (int i = 0; i < (int) is.size(); ++i) any |= a[i]->isAutomatable() && ! driven.count (i) && is[(size_t) i] != h.was[(size_t) i];
        h.was = std::move (is); return any;
    }
    std::vector<Ref> kin (const Held& h) const { std::vector<Ref> out; if (h.group.isNotEmpty()) for (auto& [k, o] : all) if (o.get() != &h && o->group == h.group && o->identifier == h.identifier) out.push_back (o); return out; }
    // Tick : un état changé doit être vu deux fois le même avant de partir. Flush : il part s'il a changé. Force : il part.
    enum Push { Tick, Flush, Force };
    // `spoke` : son état n'est plus celui que tous connaissaient, qu'il y ait quelqu'un pour le recevoir ou non.
    std::vector<juce::String> spread (Held& h, Push how, bool& spoke) {
        const bool force = how == Force;
        std::vector<juce::String> out;
        if (h.internal) { if (force) for (auto& o : kin (h)) { apply (*o, h.tree.createCopy()); out.push_back (o->key); } return out; }
        if (! h.p || h.group.isEmpty()) return out; const auto now = h.chunk(); if (now.getSize() == 0 || (! force && (h.shaky || now == h.base))) { h.seen.reset(); return out; }
        if (how == Tick && now != h.seen) { h.seen = now; return out; }
        h.seen.reset(); spoke = now != h.base;
        for (auto& o : kin (h)) if (o->p && o->chunk() != now) { o->p->setStateInformation (now.getData(), (int) now.getSize()); o->base = o->chunk(); o->dirty.store (true); o->laid = nowMs(); out.push_back (o->key); }
        if (! out.empty()) ++h.pushes; h.base = now; h.hand.store (false); return out;
    }
};
