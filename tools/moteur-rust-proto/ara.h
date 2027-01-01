// Les sources ARA (Melodyne). Inclus par l'app après rack.h ; les bancs, compilés sans ARA, n'en ont rien. Fil principal, sauf `AraPlayer::processBlock`.
// Une source est un plugin de plus, en tête de la chaîne de son clip : elle ignore ce qui entre et rend Melodyne à la tête de lecture. Fenêtre, fondus,
// gain et effets viennent après elle, comme sur un fichier. Pas d'instance = pas de plugin = l'objet joue son fichier.
#pragma once
#if JUCE_PLUGINHOST_ARA

struct AraSource; struct AraDoc;
template <typename T, typename R> static R araRef (T* p) { return juce::ARAHostModel::ConversionFunctions<T*, R>::toHostRef (p); }
template <typename T, typename R> static T* araOf (R r) { return juce::ARAHostModel::ConversionFunctions<T*, R>::fromHostRef (r); }

// JUCE garde pour lui l'instance ARA, d'où vient la vue de l'éditeur : l'adresse d'un membre privé se prend dans une instanciation explicite.
template <auto M> struct AraPeek { friend const ARA::ARAPlugInExtensionInstance* araInstance (const juce::ARAHostModel::PlugInExtensionInstance& e) { return e.*M; } };
const ARA::ARAPlugInExtensionInstance* araInstance (const juce::ARAHostModel::PlugInExtensionInstance&);
template struct AraPeek<&juce::ARAHostModel::PlugInExtensionInstance::instance>;

// ---- ce que l'hôte rend à Melodyne, une classe par interface
struct AraFile {
    juce::String path, id; juce::int64 length = 0; double sr = 0; int channels = 0; bool asked = false; AraDoc& doc; std::unique_ptr<juce::ARAHostModel::AudioSource> s;
    AraFile (AraDoc& d, const juce::String& p); ~AraFile();
    static std::unique_ptr<juce::AudioFormatReader> open (const juce::String& p) { juce::AudioFormatManager fm; fm.registerBasicFormats(); return std::unique_ptr<juce::AudioFormatReader> (fm.createReaderFor (juce::File (p))); }
};
struct AraAccess : ARA::Host::AudioAccessControllerInterface {
    struct Reader { std::unique_ptr<juce::AudioFormatReader> r; bool wide = false; juce::AudioBuffer<float> b; };
    ARA::ARAAudioReaderHostRef createAudioReaderForSource (ARA::ARAAudioSourceHostRef f, bool wide) noexcept override { return araRef<Reader, ARA::ARAAudioReaderHostRef> (new Reader { AraFile::open (araOf<AraFile> (f)->path), wide, {} }); }
    bool readAudioSamples (ARA::ARAAudioReaderHostRef h, ARA::ARASamplePosition at, ARA::ARASampleCount n, void* const to[]) noexcept override {
        auto& x = *araOf<Reader> (h); const int ch = x.r ? (int) x.r->numChannels : 0;
        if (! x.wide) { if (x.r && x.r->read (reinterpret_cast<float* const*> (to), ch, at, (int) n)) return true; for (int c = 0; c < ch; ++c) memset (to[c], 0, sizeof (float) * (size_t) n); return false; }
        x.b.setSize (std::max (1, ch), (int) n, false, false, true); const bool ok = x.r && x.r->read (x.b.getArrayOfWritePointers(), ch, at, (int) n); if (! ok) x.b.clear();
        for (int c = 0; c < ch; ++c) for (int i = 0; i < (int) n; ++i) static_cast<double*> (to[c])[i] = x.b.getSample (c, i);
        return ok;
    }
    void destroyAudioReader (ARA::ARAAudioReaderHostRef h) noexcept override { delete araOf<Reader> (h); }
};
struct AraShelf : ARA::Host::ArchivingControllerInterface {
    std::shared_ptr<juce::String> as; juce::String own; AraShelf (std::shared_ptr<juce::String> a, const char* id) : as (std::move (a)), own (juce::String::fromUTF8 (id ? id : "")) {}      // as : l'identifiant de l'archive qu'on relit
    ARA::ARASize getArchiveSize (ARA::ARAArchiveReaderHostRef h) noexcept override { return araOf<juce::MemoryBlock> (h)->getSize(); }
    bool readBytesFromArchive (ARA::ARAArchiveReaderHostRef h, ARA::ARASize at, ARA::ARASize n, ARA::ARAByte b[]) noexcept override {
        auto& m = *araOf<juce::MemoryBlock> (h); if (at + n > m.getSize()) { memset (b, 0, n); return false; } memcpy (b, static_cast<const char*> (m.getData()) + at, n); return true; }
    bool writeBytesToArchive (ARA::ARAArchiveWriterHostRef h, ARA::ARASize at, ARA::ARASize n, const ARA::ARAByte b[]) noexcept override {
        auto& m = *araOf<juce::MemoryBlock> (h); if (at + n > m.getSize()) m.setSize (at + n, true); memcpy (static_cast<char*> (m.getData()) + at, b, n); return true; }
    void notifyDocumentArchivingProgress (float) noexcept override {} void notifyDocumentUnarchivingProgress (float) noexcept override {}
    ARA::ARAPersistentID getDocumentArchiveID (ARA::ARAArchiveReaderHostRef) noexcept override { return as->isNotEmpty() ? as->toRawUTF8() : own.toRawUTF8(); }
};
// Le tempo que suit l'objet (map : une carte, sinon il ne varie pas) ; sa mesure ; do majeur, comme Tracktion quand personne n'a rien dit.
static bool sameMap (const TempoRef& a, const TempoRef& b) { return a == b || (a && b && *a == *b); }
struct AraTime { double bpm = 120; int num = 4, den = 4; TempoRef map {}; bool operator== (const AraTime& o) const { return bpm == o.bpm && num == o.num && den == o.den && sameMap (map, o.map); } };
struct AraMusic { AraTime time; int reads = 0; std::unique_ptr<juce::ARAHostModel::MusicalContext> m; };
struct AraContent : ARA::Host::ContentAccessControllerInterface {
    struct Reader { std::vector<ARA::ARAContentTempoEntry> tempo; std::vector<ARA::ARAContentBarSignature> bars; std::vector<ARA::ARAContentKeySignature> keys; };
    // Une droite entre deux entrées, pour ARA : une rampe en prend une par demi-noire, assez pour que l'œil n'y voie rien. Un saut n'en a qu'une.
    static std::vector<ARA::ARAContentTempoEntry> entries (const Tempo& m) {
        std::vector<ARA::ARAContentTempoEntry> out;
        const auto &a = m.points.front(), &z = m.points.back(); out.push_back ({ m.origin + a.t - 60, a.at - a.bpm });
        for (size_t i = 0; i < m.points.size(); ++i) {
            const auto& p = m.points[i]; if (p.t + m.origin > out.back().timePosition + 1e-6) out.push_back ({ m.origin + p.t, p.at }); if (i + 1 == m.points.size() || m.points[i + 1].bpm == p.bpm) continue;
            const auto& n = m.points[i + 1]; const int k = std::clamp ((int) (2 * (n.at - p.at)), 1, 256);
            for (int j = 1; j < k; ++j) { const double t = p.t + (n.t - p.t) * j / k; double q, bpm; m.at (t, q, bpm); if (t + m.origin > out.back().timePosition + 1e-6) out.push_back ({ m.origin + t, q }); }
        }
        out.push_back ({ m.origin + z.t + 60, z.at + z.bpm }); return out;
    }
    bool isMusicalContextContentAvailable (ARA::ARAMusicalContextHostRef, ARA::ARAContentType k) noexcept override { return k == ARA::kARAContentTypeTempoEntries || k == ARA::kARAContentTypeBarSignatures || k == ARA::kARAContentTypeKeySignatures; }
    ARA::ARAContentGrade getMusicalContextContentGrade (ARA::ARAMusicalContextHostRef, ARA::ARAContentType) noexcept override { return ARA::kARAContentGradeAdjusted; }
    ARA::ARAContentReaderHostRef createMusicalContextContentReader (ARA::ARAMusicalContextHostRef which, ARA::ARAContentType k, const ARA::ARAContentTimeRange* range) noexcept override {
        auto& music = *araOf<AraMusic> (which); if (k == ARA::kARAContentTypeTempoEntries) ++music.reads; const auto& t = music.time; auto r = std::make_unique<Reader>(); const double a = range ? range->start : 0.0, q = a * t.bpm / 60.0;
        if (k == ARA::kARAContentTypeTempoEntries && t.map) r->tempo = entries (*t.map);
        else if (k == ARA::kARAContentTypeBarSignatures && t.map) for (auto& s : t.map->signs) r->bars.push_back ({ s.num, s.den, s.at });
        else if (k == ARA::kARAContentTypeTempoEntries) r->tempo = { { a, q }, { a + 60.0, q + t.bpm } };
        else if (k == ARA::kARAContentTypeBarSignatures) r->bars = { { t.num, t.den, 0.0 } };
        else if (k == ARA::kARAContentTypeKeySignatures) { ARA::ARAContentKeySignature s {}; for (int i : { 0, 2, 4, 5, 7, 9, 11 }) s.intervals[i] = ARA::kARAKeySignatureIntervalUsed; s.name = "C Major"; r->keys = { s }; }
        else return {};
        return araRef<Reader, ARA::ARAContentReaderHostRef> (r.release());
    }
    bool isAudioSourceContentAvailable (ARA::ARAAudioSourceHostRef, ARA::ARAContentType) noexcept override { return false; }
    ARA::ARAContentGrade getAudioSourceContentGrade (ARA::ARAAudioSourceHostRef, ARA::ARAContentType) noexcept override { return ARA::kARAContentGradeInitial; }
    ARA::ARAContentReaderHostRef createAudioSourceContentReader (ARA::ARAAudioSourceHostRef, ARA::ARAContentType, const ARA::ARAContentTimeRange*) noexcept override { return {}; }
    ARA::ARAInt32 getContentReaderEventCount (ARA::ARAContentReaderHostRef h) noexcept override { auto& r = *araOf<Reader> (h); return (ARA::ARAInt32) (r.tempo.size() + r.bars.size() + r.keys.size()); }      // un seul des trois est plein
    const void* getContentReaderDataForEvent (ARA::ARAContentReaderHostRef h, ARA::ARAInt32 i) noexcept override { auto& r = *araOf<Reader> (h); const auto k = (size_t) i; if (k < r.tempo.size()) return &r.tempo[k]; if (k < r.bars.size()) return &r.bars[k]; return k < r.keys.size() ? &r.keys[k] : nullptr; }
    void destroyContentReader (ARA::ARAContentReaderHostRef h) noexcept override { delete araOf<Reader> (h); }
};
// Ces nouvelles tombent au milieu d'un appel à Melodyne : elles sont notées ici, et dites au tour suivant (Bay::tick).
struct AraNews { std::set<const void*> files, objects; std::vector<std::array<double, 3>> asks; std::mutex lock; };
struct AraUpdate : ARA::Host::ModelUpdateControllerInterface {
    std::shared_ptr<AraNews> n; AraUpdate (std::shared_ptr<AraNews> x) : n (std::move (x)) {}
    void notifyAudioSourceAnalysisProgress (ARA::ARAAudioSourceHostRef, ARA::ARAAnalysisProgressState, float) noexcept override {}
    void notifyAudioSourceContentChanged (ARA::ARAAudioSourceHostRef f, const ARA::ARAContentTimeRange*, ARA::ContentUpdateScopes) noexcept override { std::lock_guard<std::mutex> g (n->lock); n->files.insert (araOf<AraFile> (f)); }
    void notifyAudioModificationContentChanged (ARA::ARAAudioModificationHostRef s, const ARA::ARAContentTimeRange*, ARA::ContentUpdateScopes) noexcept override { std::lock_guard<std::mutex> g (n->lock); n->objects.insert (araOf<AraSource> (s)); }
    void notifyPlaybackRegionContentChanged (ARA::ARAPlaybackRegionHostRef s, const ARA::ARAContentTimeRange*, ARA::ContentUpdateScopes) noexcept override { std::lock_guard<std::mutex> g (n->lock); n->objects.insert (araOf<AraSource> (s)); }
    void notifyDocumentDataChanged() noexcept override {}
};
struct AraAsk : ARA::Host::PlaybackControllerInterface {
    std::shared_ptr<AraNews> n; AraAsk (std::shared_ptr<AraNews> x) : n (std::move (x)) {}
    void say (int k, double a = 0, double b = 0) { std::lock_guard<std::mutex> g (n->lock); n->asks.push_back ({ (double) k, a, b }); }
    void requestStartPlayback() noexcept override { say (0); } void requestStopPlayback() noexcept override { say (1); } void requestSetPlaybackPosition (ARA::ARATimePosition t) noexcept override { say (2, t); }
    void requestSetCycleRange (ARA::ARATimePosition a, ARA::ARATimeDuration d) noexcept override { say (3, a, d); } void requestEnableCycle (bool on) noexcept override { say (4, on); }
};

// ---- le modèle : un document par projet et par plugin, un fichier partagé par ses objets, une instance par objet
struct AraDoc {
    juce::ARAFactoryWrapper factory; std::shared_ptr<juce::String> as = std::make_shared<juce::String>(); std::shared_ptr<AraNews> news = std::make_shared<AraNews>();
    std::set<juce::String> ids; std::map<juce::String, std::weak_ptr<AraFile>> files; std::unique_ptr<juce::ARAHostDocumentController> host;
    std::shared_ptr<AraMusic> plain; std::vector<std::weak_ptr<AraMusic>> maps;      // un contexte musical par carte suivie, plain : le tempo unique du projet
    AraDoc (juce::ARAFactoryWrapper f, const AraTime& t) : factory (std::move (f)) {
        host = juce::ARAHostDocumentController::create (factory, "objekat", std::make_unique<AraAccess>(), std::make_unique<AraShelf> (as, factory.get()->documentArchiveID), std::make_unique<AraContent>(), std::make_unique<AraUpdate> (news), std::make_unique<AraAsk> (news));
        if (host) plain = context (t);
    }
    std::shared_ptr<AraMusic> context (const AraTime& t) {
        auto x = std::make_shared<AraMusic>(); x->time = t; auto p = juce::ARAHostModel::MusicalContext::getEmptyProperties();
        x->m = std::make_unique<juce::ARAHostModel::MusicalContext> (araRef<AraMusic, ARA::ARAMusicalContextHostRef> (x.get()), dc(), p); return x;
    }
    // Celui de cette carte. mine : celui de qui demande ; s'il est seul à le tenir, il est corrigé sur place.
    std::shared_ptr<AraMusic> music (const TempoRef& map, const std::shared_ptr<AraMusic>& mine = {}) {
        if (! map) return plain; for (auto it = maps.begin(); it != maps.end();) { if (auto x = it->lock()) { if (sameMap (x->time.map, map)) return x; ++it; } else it = maps.erase (it); }
        if (mine && mine != plain && mine.use_count() == 2) { mine->time.map = map; tell (*mine); return mine; }      // music et was
        auto x = context ({ 120, 4, 4, map }); maps.push_back (x); return x;
    }
    void tell (AraMusic& x) { const juce::ARAEditGuard g (dc()); dc().updateMusicalContextContent (x.m->getPluginRef(), nullptr, ARA::ContentUpdateScopes::timelineIsAffected()); }
    ARA::Host::DocumentController& dc() const { return host->getDocumentController(); }
    // Un identifiant ne sert qu'une fois à la fois : la source qu'on vient de retirer vit encore, le temps que le graphe la lâche.
    juce::String claim (const juce::String& base) { auto id = base; for (int k = 1; ! ids.insert (id).second; ++k) id = base + "-" + juce::String (k); return id; }
    std::shared_ptr<AraFile> file (const juce::String& path) {
        const auto key = path + "|" + juce::String (juce::File (path).getLastModificationTime().toMilliseconds()); if (auto f = files[key].lock()) return f;
        auto f = std::make_shared<AraFile> (*this, path); if (f->length <= 0) return nullptr; files[key] = f; return f;
    }
    void setTime (const AraTime& t) { if (t == plain->time) return; plain->time = t; tell (*plain); }
    bool takes (const juce::String& id) const {
        const auto& f = *factory.get(); if (id.isEmpty() || juce::String::fromUTF8 (f.documentArchiveID) == id) return true;
        for (ARA::ARASize i = 0; f.compatibleDocumentArchiveIDs && i < f.compatibleDocumentArchiveIDsCount; ++i) if (juce::String::fromUTF8 (f.compatibleDocumentArchiveIDs[i]) == id) return true;
        return false;
    }
};
inline AraFile::AraFile (AraDoc& d, const juce::String& p) : path (p), doc (d) {
    auto r = open (p); if (! r || r->lengthInSamples <= 0) return; length = r->lengthInSamples; sr = r->sampleRate; channels = (int) r->numChannels;
    id = d.claim (juce::String::toHexString (p.hashCode64())); const auto name = juce::File (p).getFileName(); auto q = juce::ARAHostModel::AudioSource::getEmptyProperties();
    q.name = name.toRawUTF8(); q.persistentID = id.toRawUTF8(); q.sampleCount = length; q.sampleRate = sr; q.channelCount = channels; q.merits64BitSamples = ARA::kARAFalse;
    s = std::make_unique<juce::ARAHostModel::AudioSource> (araRef<AraFile, ARA::ARAAudioSourceHostRef> (this), d.dc(), q); s->enableAudioSourceSamplesAccess (true);
}
inline AraFile::~AraFile() { if (s) { s->enableAudioSourceSamplesAccess (false); s.reset(); } doc.ids.erase (id); std::lock_guard<std::mutex> g (doc.news->lock); doc.news->files.erase (this); }

struct AraHead : juce::AudioPlayHead {
    Transport* clock; std::atomic<int64_t> time { 0 }; std::atomic<int> playing { 0 }; AraHead (Transport* c) : clock (c) {}
    juce::Optional<PositionInfo> getPosition() const override { const auto was = tlHead; tlHead = { time.load(), playing.load() }; auto r = clock->getPosition(); tlHead = was; return r; }
};
struct AraSource {
    using M = juce::ARAHostModel::AudioModification; using R = juce::ARAHostModel::PlaybackRegion; using Q = juce::ARAHostModel::RegionSequence;
    juce::String key, modID, name; AraDef at; std::shared_ptr<AraDoc> doc; std::shared_ptr<AraMusic> music; std::shared_ptr<AraFile> file; std::unique_ptr<M> mod; std::unique_ptr<Q> seq; std::unique_ptr<R> region;
    AraHead head; std::unique_ptr<juce::AudioPluginInstance> p; juce::ARAHostModel::PlugInExtensionInstance ext; juce::ARAHostModel::PlaybackRendererInterface render; juce::ARAHostModel::EditorRendererInterface edit;
    juce::CriticalSection lock; std::atomic<double> origin { 0 }; std::shared_ptr<std::array<float, 4>> last = std::make_shared<std::array<float, 4>>(); int serial = 0; bool stale = false;
    AraSource (Transport* c) : head (c) { last->fill (NAN); }
    ~AraSource() {
        if (p) p->releaseResources(); if (region) { if (edit.isValid()) edit.remove (*region); if (render.isValid()) render.remove (*region); }
        render = {}; edit = {}; if (p) { p->setPlayHead (nullptr); p.reset(); }
        region.reset(); seq.reset(); music.reset(); mod.reset(); if (! doc) return; file.reset(); doc->ids.erase (modID); std::lock_guard<std::mutex> g (doc->news->lock); doc->news->objects.erase (this);
    }
    ARA::ARAPlaybackRegionProperties where() const {
        auto q = R::getEmptyProperties(); q.transformationFlags = ARA::kARAPlaybackTransformationNoChanges; q.startInModificationTime = at.offset; q.durationInModificationTime = q.durationInPlaybackTime = std::max (1e-3, at.duration);
        q.startInPlaybackTime = at.start; q.musicalContextRef = music->m->getPluginRef(); q.regionSequenceRef = seq->getPluginRef(); return q;
    }
    ARA::ARARegionSequenceProperties row() const { auto q = Q::getEmptyProperties(); q.orderIndex = 0; q.musicalContextRef = music->m->getPluginRef(); return q; }
    void place (const AraDef& d) {
        if (! sameMap (d.tempo, at.tempo)) {
            const juce::ARAEditGuard g (doc->dc()); at.tempo = d.tempo; const auto was = music; music = doc->music (d.tempo, was); seq->update (row()); region->update (where());
        }
        if (d.start == at.start && d.duration == at.duration && d.offset == at.offset) return; at.start = d.start; at.duration = d.duration; at.offset = d.offset; region->update (where()); origin.store (at.start - at.offset); }
    void prepare (double sr, int n) { const juce::ScopedLock g (lock); p->releaseResources(); p->setRateAndBufferSizeDetails (sr, n); p->prepareToPlay (sr, n); }
};

// Ce que tient le graphe : la source, vue depuis UN état du projet. La région a déjà pris sa nouvelle place quand un graphe d'avant joue encore : il compte
// l'écart, et reste juste jusqu'à son dernier bloc. Son retard n'est pas annoncé, comme chez Tracktion (Melodyne n'en a pas).
struct AraPlayer : juce::AudioPluginInstance {
    std::shared_ptr<AraSource> s; double from; double rate;
    AraPlayer (std::shared_ptr<AraSource> x, const AraDef& d, double sr) : juce::AudioPluginInstance (BusesProperties().withInput ("in", juce::AudioChannelSet::stereo()).withOutput ("out", juce::AudioChannelSet::stereo())), s (std::move (x)), from (d.start - d.offset), rate (sr) {}
    void processBlock (juce::AudioBuffer<float>& b, juce::MidiBuffer& m) override {
        const juce::ScopedTryLock g (s->lock); if (! g.isLocked() || ! s->p) { b.clear(); return; }
        s->head.time.store (tlHead.time + std::llround ((s->origin.load() - from) * rate)); s->head.playing.store (tlHead.playing); m.clear(); b.clear(); runInstance (*s->p, b, m, nullptr);
    }
    using juce::AudioPluginInstance::processBlock;
    const juce::String getName() const override { return s->name; } double getTailLengthSeconds() const override { return 0; } bool acceptsMidi() const override { return false; } bool producesMidi() const override { return false; }
    juce::AudioProcessorEditor* createEditor() override { return nullptr; } bool hasEditor() const override { return false; } int getNumPrograms() override { return 1; } int getCurrentProgram() override { return 0; } void setCurrentProgram (int) override {}
    const juce::String getProgramName (int) override { return {}; } void changeProgramName (int, const juce::String&) override {} void getStateInformation (juce::MemoryBlock&) override {} void setStateInformation (const void*, int) override {}
    void prepareToPlay (double, int) override {} void releaseResources() override {} void fillInPluginDescription (juce::PluginDescription& d) const override { d.name = s->name; }
};

struct Bay {
    using Ref = std::shared_ptr<AraSource>;
    juce::AudioPluginFormatManager& fm; Transport* clock; double sr; int block; bool offline; AraTime time; std::function<int()> serial; std::map<juce::String, Ref> all; std::vector<Ref> shelf; std::map<juce::String, std::shared_ptr<AraDoc>> docs; std::set<juce::String> missed; long opened = 0, closed = 0; double told = 0;
    Bay (juce::AudioPluginFormatManager& f, Transport* c, double rate, int n, bool off, std::function<int()> s) : fm (f), clock (c), sr (rate), block (n), offline (off), serial (std::move (s)) {}
    Ref find (const juce::String& k) const { auto it = all.find (k); return it == all.end() ? nullptr : it->second; }

    // Le module, chargé pour savoir. Sa description exacte et sa fabrique restent toute la session : les rendre fermerait ARA dans le module.
    static const juce::PluginDescription* resolve (juce::AudioPluginFormatManager& fm, const juce::String& identifier, const juce::String& name, bool& definitive) {
        static auto* known = new std::map<juce::String, juce::PluginDescription>(); definitive = false; if (! juce::File::isAbsolutePath (identifier) || ! juce::File (identifier).exists()) return nullptr;
        if (auto it = known->find (identifier); it != known->end()) return &it->second;
        juce::OwnedArray<juce::PluginDescription> types; for (auto* f : fm.getFormats()) if (f->getName() == "VST3") { f->findAllTypesForFile (types, identifier); break; }
        const juce::PluginDescription* best = nullptr; for (auto* t : types) if (t->hasARAExtension && (! best || t->name.equalsIgnoreCase (name))) best = t;
        if (! best) { definitive = ! types.isEmpty(); return nullptr; } return &known->emplace (identifier, *best).first->second;
    }
    static const juce::ARAFactoryResult& factory (juce::AudioPluginFormatManager& fm, const juce::PluginDescription& d) {
        static auto* made = new std::map<juce::String, juce::ARAFactoryResult>(); auto it = made->find (d.fileOrIdentifier);
        if (it == made->end()) { juce::ARAFactoryResult r; fm.createARAFactoryAsync (d, [&r] (juce::ARAFactoryResult x) { r = std::move (x); }); it = made->emplace (d.fileOrIdentifier, std::move (r)).first; } return it->second;
    }

    // Vide : posée. Sinon, pourquoi non ; l'objet joue alors son fichier.
    juce::String set (const juce::String& key, const AraDef& d) {
        if (auto s = find (key)) { if (s->at.file == d.file) return "already_ara"; drop (key); }
        bool sure = false; const auto* desc = resolve (fm, d.identifier, d.name, sure); if (! desc) return sure ? "not_ara_plugin" : "ara_setup_failed";
        const auto& f = factory (fm, *desc); if (! f.araFactory.get()) return "ara_setup_failed";
        auto& doc = docs[d.identifier]; if (! doc) doc = std::make_shared<AraDoc> (f.araFactory, time); if (! doc->host) { docs.erase (d.identifier); return "ara_setup_failed"; } doc->setTime (time);
        auto s = std::make_shared<AraSource> (clock); s->key = key; s->at = d; s->doc = doc; juce::String err;
        if (! (s->file = doc->file (d.file))) return "ara_setup_failed";
        s->p = fm.createPluginInstance (*desc, sr, block, err); if (! s->p) { fprintf (stderr, "ARA : %s\n", err.toRawUTF8()); return "ara_setup_failed"; }
        s->name = s->p->getName(); s->p->setNonRealtime (offline); s->p->setPlayConfigDetails (2, 2, sr, block); s->p->setPlayHead (&s->head);
        constexpr auto roles = ARA::kARAPlaybackRendererRole | ARA::kARAEditorRendererRole | ARA::kARAEditorViewRole; s->ext = doc->host->bindDocumentToPluginInstance (*s->p, roles, roles); if (! s->ext.isValid()) return "ara_setup_failed";
        s->render = s->ext.getPlaybackRendererInterface(); s->edit = s->ext.getEditorRendererInterface(); if (! s->render.isValid()) return "ara_setup_failed";
        {
            const juce::ARAEditGuard g (doc->dc());
            s->modID = doc->claim (juce::String::toHexString (d.file.hashCode64() ^ key.hashCode64())); auto q = AraSource::M::getEmptyProperties(); q.persistentID = s->modID.toRawUTF8();
            s->mod = std::make_unique<AraSource::M> (araRef<AraSource, ARA::ARAAudioModificationHostRef> (s.get()), doc->dc(), *s->file->s, q);
            s->music = doc->music (d.tempo); s->seq = std::make_unique<AraSource::Q> (araRef<AraSource, ARA::ARARegionSequenceHostRef> (s.get()), doc->dc(), s->row());
            s->region = std::make_unique<AraSource::R> (araRef<AraSource, ARA::ARAPlaybackRegionHostRef> (s.get()), doc->dc(), *s->mod, s->where()); s->origin.store (d.start - d.offset);
        }
        s->render.add (*s->region); if (s->edit.isValid()) s->edit.add (*s->region); s->p->prepareToPlay (sr, block);
        restore (*s, d); s->serial = serial(); all[key] = s; ++opened; return {};
    }
    // La source archivée n'est relue que si personne d'autre ne la tient : Melodyne effacerait sinon les retouches des autres.
    static void restore (AraSource& s, const AraDef& d) {
        juce::MemoryBlock m; if (d.data.isEmpty() || ! m.fromBase64Encoding (d.data) || m.getSize() == 0) return; auto& doc = *s.doc;
        if (! doc.takes (d.docArchiveID)) { fprintf (stderr, "ARA : archive d'un autre plugin (%s), laissée de côté\n", d.docArchiveID.toRawUTF8()); return; }
        doc.dc().notifyModelUpdates(); ARA::ARARestoreObjectsFilter f = juce::makeARASizedStruct (&ARA::ARARestoreObjectsFilter::audioModificationCurrentIDs); f.documentData = ARA::kARAFalse;
        ARA::ARAPersistentID a = d.sourceID.toRawUTF8(), b = s.file->id.toRawUTF8(), x = d.modID.toRawUTF8(), y = s.modID.toRawUTF8();
        if (d.sourceID != s.file->id || s.file.use_count() <= 1) { f.audioSourceIDsCount = 1; f.audioSourceArchiveIDs = &a; f.audioSourceCurrentIDs = &b; }
        if (d.modID.isNotEmpty()) { f.audioModificationIDsCount = 1; f.audioModificationArchiveIDs = &x; f.audioModificationCurrentIDs = &y; }
        const juce::ARAEditGuard g (doc.dc()); *doc.as = d.docArchiveID; if (! doc.dc().restoreObjectsFromArchive (araRef<juce::MemoryBlock, ARA::ARAArchiveReaderHostRef> (&m), &f)) fprintf (stderr, "ARA : archive mal relue\n"); doc.as->clear();
    }
    static juce::MemoryBlock capture (AraSource& s) {
        juce::MemoryBlock m; auto& dc = s.doc->dc(); dc.notifyModelUpdates(); const auto file = s.file->s->getPluginRef(); const auto mod = s.mod->getPluginRef();
        ARA::ARAStoreObjectsFilter f = juce::makeARASizedStruct (&ARA::ARAStoreObjectsFilter::audioModificationRefs); f.documentData = ARA::kARAFalse; f.audioSourceRefsCount = 1; f.audioSourceRefs = &file; f.audioModificationRefsCount = 1; f.audioModificationRefs = &mod;
        if (! dc.storeObjectsToArchive (araRef<juce::MemoryBlock, ARA::ARAArchiveWriterHostRef> (&m), &f)) m.reset(); if (m.getSize() > 0) s.stale = false; return m;
    }
    static bool analysing (AraSource& s) {
        const auto& f = *s.doc->factory.get(); std::vector<ARA::ARAContentType> types; for (auto t : { ARA::kARAContentTypeBarSignatures, ARA::kARAContentTypeTempoEntries }) for (ARA::ARASize i = 0; i < f.analyzeableContentTypesCount; ++i) if (f.analyzeableContentTypes[i] == t) types.push_back (t);
        if (types.empty()) return false; auto& dc = s.doc->dc(); const auto ref = s.file->s->getPluginRef(); if (! s.file->asked) { s.file->asked = true; dc.requestAudioSourceContentAnalysis (ref, types.size(), types.data()); }
        return std::any_of (types.begin(), types.end(), [&] (auto t) { return dc.isAudioSourceContentAnalysisIncomplete (ref, t); });
    }
    struct Note { int pitch; double start, duration; float level; };
    // En temps du fichier : de la région si Melodyne les donne ainsi (retouches comprises), sinon de la modification, sinon de l'analyse.
    static std::vector<Note> notes (AraSource& s) {
        auto& dc = s.doc->dc(); constexpr auto K = ARA::kARAContentTypeNotes; ARA::ARAContentReaderRef r = nullptr; double shift = 0; std::vector<Note> out;
        if (dc.isPlaybackRegionContentAvailable (s.region->getPluginRef(), K)) { r = dc.createPlaybackRegionContentReader (s.region->getPluginRef(), K, nullptr); shift = s.at.offset - s.at.start; }
        if (! r && dc.isAudioModificationContentAvailable (s.mod->getPluginRef(), K)) r = dc.createAudioModificationContentReader (s.mod->getPluginRef(), K, nullptr);
        if (! r && dc.isAudioSourceContentAvailable (s.file->s->getPluginRef(), K)) r = dc.createAudioSourceContentReader (s.file->s->getPluginRef(), K, nullptr);
        if (! r) return out;
        for (int i = 0; i < dc.getContentReaderEventCount (r); ++i) if (auto* n = static_cast<const ARA::ARAContentNote*> (dc.getContentReaderDataForEvent (r, i)); n && n->pitchNumber != ARA::kARAInvalidPitchNumber) out.push_back ({ n->pitchNumber, n->startPosition + shift, n->noteDuration, n->volume });
        dc.destroyContentReader (r); return out;
    }

    // ---- qui est là. Une source retirée joue encore dans le graphe d'avant : elle attend que plus personne ne la tienne.
    void drop (const juce::String& key) { auto it = all.find (key); if (it == all.end()) return; shelf.push_back (it->second); all.erase (it); }
    Doc::Open lend (const PluginDef& d, const juce::String& id) {
        if (id != d.uid) return {}; auto s = find (id);
        if (s) s->place (*d.ara); else { for (auto it = shelf.rbegin(); it != shelf.rend() && ! s; ++it) if ((*it)->key == id) s = *it; if (! s) { missed.insert (id); return {}; } }      // un document d'avant le retrait : la source part avec lui
        return { {}, std::make_shared<AraPlayer> (s, *d.ara, sr), s->last, s->serial };
    }
    bool closeOne() {
        auto it = std::find_if (shelf.begin(), shelf.end(), [] (auto& s) { return s.use_count() == 1; }); if (it == shelf.end()) return false;
        auto s = std::move (*it); shelf.erase (it); s.reset(); ++closed; if (all.empty() && shelf.empty()) docs.clear(); return true;
    }
    void prepare (double rate, int n) { sr = rate; block = n; for (auto& [k, s] : all) s->prepare (sr, block); for (auto& s : shelf) s->prepare (sr, block); }
    // Quatre fois par seconde : ce que Melodyne a à dire. `changed` : cet objet a été retouché, ou son analyse vient de finir.
    void tick (const std::function<void (const juce::String&)>& changed, const std::function<void (int, double, double)>& ask, bool now = false) {
        const double t = juce::Time::getMillisecondCounterHiRes(); if (! now && t - told < 250) return; told = t; std::vector<juce::String> keys;
        for (auto& [id, d] : docs) {
            d->setTime (time); d->dc().notifyModelUpdates(); std::set<const void*> files, objects; std::vector<std::array<double, 3>> asks; { std::lock_guard<std::mutex> g (d->news->lock); files.swap (d->news->files); objects.swap (d->news->objects); asks.swap (d->news->asks); }
            for (auto& [k, s] : all) if (s->doc == d && (files.count (s->file.get()) || objects.count (s.get()))) { s->stale = true; keys.push_back (k); }
            for (auto& a : asks) if (ask) ask ((int) a[0], a[1], a[2]);
        }
        if (changed) for (auto& k : keys) changed (k);
    }
};
#endif
