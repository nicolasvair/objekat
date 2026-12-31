// La carte de tempo que suit un objet, telle qu'un plugin la reçoit (docs/spec/moteur/tempo.md, S-TMP-03 à 06). Lue sur le fil audio : rien n'y change une fois faite.
// Le document compte les notes à UN tempo (l'app les a posées à leur instant) ; la carte ne sert qu'à dire où l'on en est.
#pragma once
struct Beat { double bpm = 120, ppq = 0, bar = 0; int32_t num = 4, den = 4; };
struct Tempo {
    struct Point { double at, bpm, t; }; struct Sign { double at; int num, den; }; struct Turn { double start, in, out; };
    // points : en noires, et l'instant de chacun depuis la mesure 1 ; turns : les boucles qui répètent ce que la carte compte, de la plus grande à la plus petite.
    std::vector<Point> points; std::vector<Sign> signs; std::vector<Turn> turns; double origin = 0;

    static std::shared_ptr<Tempo> read (const juce::var& map, double origin) {
        if (! map.isObject()) return {}; auto m = std::make_shared<Tempo>(); m->origin = origin;
        for (int i = 0; i < map["points"].size(); ++i) m->points.push_back ({ (double) map["points"][i]["at"], std::max (1.0, (double) map["points"][i]["bpm"]), 0 });
        for (int i = 0; i < map["signatures"].size(); ++i) { const auto s = map["signatures"][i]; m->signs.push_back ({ (double) s["at"], std::max (1, (int) s["numerator"]), std::max (1, (int) s["denominator"]) }); }
        if (m->points.empty()) return {}; if (m->signs.empty()) m->signs.push_back ({ 0, 4, 4 });
        auto& p = m->points; p[0].t = p[0].at * 60 / p[0].bpm; for (size_t i = 1; i < p.size(); ++i) p[i].t = p[i - 1].t + 120 * (p[i].at - p[i - 1].at) / (p[i - 1].bpm + p[i].bpm);
        return m;
    }
    // Entre deux points le tempo va tout droit dans le TEMPS ; avant le premier et après le dernier, il ne varie pas. `t` : depuis la mesure 1.
    void at (double t, double& q, double& bpm) const {
        size_t i = (size_t) (std::upper_bound (points.begin(), points.end(), t + 1e-9, [] (double x, const Point& p) { return x < p.t; }) - points.begin());
        if (i == 0 || i == points.size()) { const auto& p = i == 0 ? points[0] : points[i - 1]; bpm = p.bpm; q = p.at + (t - p.t) * p.bpm / 60; return; }
        const auto &a = points[i - 1], &b = points[i]; const double d = t - a.t, k = (b.bpm - a.bpm) / (b.t - a.t); bpm = a.bpm + k * d; q = a.at + (a.bpm + k * d / 2) * d / 60;
    }
    double local (double t) const { for (auto& f : turns) t = f.in + (t < f.start ? t - f.start : std::fmod (t - f.start + 1e-9, f.out - f.in)); return t; }
    Beat beat (double timeline) const {
        Beat b; at (local (timeline) - origin, b.ppq, b.bpm); const Sign* s = &signs[0]; for (auto& x : signs) if (x.at <= b.ppq + 1e-6) s = &x;
        const double len = 4.0 * s->num / s->den; b.num = s->num; b.den = s->den; b.bar = s->at + std::floor ((b.ppq - s->at) / len + 1e-9) * len; return b;
    }
    bool operator== (const Tempo& o) const {
        auto same = [] (auto& a, auto& b, auto f) { return a.size() == b.size() && std::equal (a.begin(), a.end(), b.begin(), f); };
        return origin == o.origin && same (points, o.points, [] (auto& x, auto& y) { return x.at == y.at && x.bpm == y.bpm; }) && same (signs, o.signs, [] (auto& x, auto& y) { return x.at == y.at && x.num == y.num && x.den == y.den; });
    }
};
using TempoRef = std::shared_ptr<const Tempo>;
static thread_local const Tempo* tlTempo = nullptr;      // celle du plugin qui tourne ; nulle : le projet n'en a qu'un, celui du Transport
static thread_local const Beat* tlBeat = nullptr;        // dans un hôte : ce que l'app lui a dit, elle seule a les cartes
