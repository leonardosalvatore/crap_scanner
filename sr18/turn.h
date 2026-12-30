// What happens to one turn of the SR18 before the viewer gets it: the way each surface faces is
// worked out from the points around it, and places that are known well enough are left out.
//
// Plain arithmetic without the SDK, so that test_turn.cpp can check it.
#pragma once
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <numeric>
#include <unordered_map>
#include <vector>

constexpr int CHANNELS = 18;

// Metres: x right, y forward (the side the cable comes out of), z up. The viewer's scanner axes.
struct Vec {
    float x = 0, y = 0, z = 0;
    Vec operator+(Vec o) const { return {x + o.x, y + o.y, z + o.z}; }
    Vec operator-(Vec o) const { return {x - o.x, y - o.y, z - o.z}; }
    Vec operator*(float k) const { return {x * k, y * k, z * k}; }
    float dot(Vec o) const { return x * o.x + y * o.y + z * o.z; }
    float len() const { return std::sqrt(dot(*this)); }
};

struct Sample {
    Vec p;
    uint8_t refl = 0;
    bool ok = false;  // something was hit, within the range asked for
    bool beyond = false;  // something was hit, but further away than that
    bool made = false;  // nothing was, and this closes a hole. See Turn::fill_holes
};

struct Point {
    Vec p, n;
    uint8_t refl;
};

// A unit vector in one byte: octahedral, 4 bits per coordinate. Mirror of decNormal in the
// firmware and decode_normal in protocol.gd.
inline uint8_t encodeNormal(Vec n) {
    n = n * (1.0f / (std::fabs(n.x) + std::fabs(n.y) + std::fabs(n.z)));
    float u = n.x, v = n.y;
    if (n.z < 0) {
        u = (1 - std::fabs(n.y)) * (n.x >= 0 ? 1 : -1);
        v = (1 - std::fabs(n.x)) * (n.y >= 0 ? 1 : -1);
    }
    auto q = [](float a) { return std::clamp((int)std::lround((a + 1) * 7.5f), 0, 15); };
    return (uint8_t)(q(u) | q(v) << 4);
}

// The direction in which these scatter least and the one in which they scatter most, from their
// covariance {xx, xy, xz, yy, yz, zz}. Jacobi rotations.
struct Spread { Vec least, most; float a, b, c; };  // a <= b <= c, the variances
inline Spread spread(const std::array<double, 6>& s) {
    double m[3][3] = {{s[0], s[1], s[2]}, {s[1], s[3], s[4]}, {s[2], s[4], s[5]}};
    double v[3][3] = {{1, 0, 0}, {0, 1, 0}, {0, 0, 1}};
    for (int round = 0; round < 12; ++round) {
        for (int p = 0; p < 2; ++p) for (int q = p + 1; q < 3; ++q) {
            if (std::fabs(m[p][q]) < 1e-15) continue;
            double t = (m[q][q] - m[p][p]) / (2 * m[p][q]);
            t = (t >= 0 ? 1 : -1) / (std::fabs(t) + std::sqrt(t * t + 1));
            double c = 1 / std::sqrt(t * t + 1), d = t * c;
            for (int k = 0; k < 3; ++k) {
                double a = m[k][p], b = m[k][q];
                m[k][p] = c * a - d * b; m[k][q] = d * a + c * b;
            }
            for (int k = 0; k < 3; ++k) {
                double a = m[p][k], b = m[q][k];
                m[p][k] = c * a - d * b; m[q][k] = d * a + c * b;
            }
            for (int k = 0; k < 3; ++k) {
                double a = v[k][p], b = v[k][q];
                v[k][p] = c * a - d * b; v[k][q] = d * a + c * b;
            }
        }
    }
    int o[3] = {0, 1, 2};
    std::sort(o, o + 3, [&](int a, int b) { return m[a][a] < m[b][b]; });
    auto axis = [&](int i) { return Vec{(float)v[0][i], (float)v[1][i], (float)v[2][i]}; };
    return {axis(o[0]), axis(o[2]), (float)m[o[0]][o[0]], (float)m[o[1]][o[1]], (float)m[o[2]][o[2]]};
}

class Turn {
public:
    // row by row, one per channel, columns in the order they were measured
    std::vector<Sample> samples;
    int columns = 0;
    // How many columns each channel looks ahead of the first: they do not all point the same way
    std::array<int, CHANNELS> ahead{};

    void setAngles(const float horizontal_deg[CHANNELS], int cols) {
        for (int c = 0; c < CHANNELS; ++c)
            ahead[c] = (int)std::lround((horizontal_deg[c] - horizontal_deg[0]) * cols / 360.0f);
    }

    const Sample& at(int ch, int col) const { return samples[(size_t)ch * columns + wrap(col)]; }

    // A point with nothing about as far away right beside it. The sensor makes up a few of these a
    // minute, at any distance at all, and a single one would stretch the viewer's distance colours.
    bool alone(int ch, int col) const {
        const float r = at(ch, col).p.len();
        int beside = 0;
        for (int c = std::max(ch - 1, 0); c <= std::min(ch + 1, CHANNELS - 1); ++c)
            for (int k = -2; k <= 2; ++k) {
                const Sample& s = at(c, col + ahead[ch] - ahead[c] + k);
                beside += s.ok && std::fabs(s.p.len() - r) < 0.1f + 0.1f * r;
            }
        return beside < 3;  // itself and one more
    }

    void drop_strays() {
        std::vector<size_t> strays;
        for (int ch = 0; ch < CHANNELS; ++ch)
            for (int col = 0; col < columns; ++col)
                if (at(ch, col).ok && alone(ch, col)) strays.push_back((size_t)ch * columns + col);
        for (size_t i : strays) samples[i].ok = false;
    }

    // Closes small holes, where nothing came back: off something dark or shiny, or through dirt. Only
    // between two samples that can be on the same surface, and never where something was seen further
    // away. Returns how many samples were made up.
    int fill_holes() {
        constexpr int WIDEST = 12;  // columns
        int made = 0;
        for (int ch = 0; ch < CHANNELS; ++ch) {
            int from = 0;
            while (from < columns && !at(ch, from).ok) ++from;
            if (from == columns) continue;
            for (int k = 1, last = 0; k <= columns; ++k) {
                if (!at(ch, from + k).ok) continue;
                const int run = k - last - 1;
                if (run > 0 && run <= WIDEST && same_surface(at(ch, from + last), at(ch, from + k))) {
                    const Sample a = at(ch, from + last), b = at(ch, from + k);
                    for (int i = 1; i <= run; ++i)
                        made += make(ch, from + last + i, a, b, (float)i / (run + 1));
                }
                last = k;
            }
        }
        // Then a single row missing between two others
        const std::vector<Sample> was = samples;
        auto then = [&](int ch, int col) -> const Sample& { return was[(size_t)ch * columns + wrap(col)]; };
        for (int ch = 1; ch + 1 < CHANNELS; ++ch) for (int col = 0; col < columns; ++col) {
            if (then(ch, col).ok) continue;
            const Sample& a = then(ch - 1, col + ahead[ch] - ahead[ch - 1]);
            const Sample& b = then(ch + 1, col + ahead[ch] - ahead[ch + 1]);
            if (a.ok && b.ok && same_surface(a, b)) made += make(ch, col, a, b, 0.5f);
        }
        return made;
    }

    // Which way the surface faces at a sample: a plane through what lies around it, on its own
    // channel and the ones above and below. Neighbours that are far off in space count for little,
    // as they are likely to be on something else.
    Vec normal(int ch, int col) const {
        constexpr int SIDE = 5;         // columns either way: about as far as the next channel
        constexpr float NEAR = 0.07f;   // of the range; how far a neighbour may be off
        constexpr float NOISE = 0.02f;  // metres
        const Vec p = at(ch, col).p;
        const float r = p.len();
        const Vec dir = p * (1.0f / r);
        const float reach = NEAR * r + NOISE;
        Vec near[3 * (2 * SIDE + 1)];
        float w[3 * (2 * SIDE + 1)];
        int n = 0;
        for (int c = std::max(ch - 1, 0); c <= std::min(ch + 1, CHANNELS - 1); ++c) {
            for (int k = -SIDE; k <= SIDE; ++k) {
                const Sample& s = at(c, col + ahead[ch] - ahead[c] + k);
                if (!s.ok) continue;
                const Vec d = s.p - p;
                const float e = d.len() / reach;
                if (e > 4) continue;
                near[n] = d;
                w[n++] = 1 / (1 + e * e);
            }
        }
        Vec best = dir * -1.0f;  // facing the scanner, unless the points say otherwise
        for (int pass = 0; pass < 2; ++pass) {
            double sum = 0;
            Vec mean;
            for (int i = 0; i < n; ++i) { mean = mean + near[i] * w[i]; sum += w[i]; }
            if (n < 5 || sum <= 0) break;
            mean = mean * (float)(1 / sum);
            std::array<double, 6> s{};
            for (int i = 0; i < n; ++i) {
                const Vec d = near[i] - mean;
                const double k = w[i] / sum;
                s[0] += k * d.x * d.x; s[1] += k * d.x * d.y; s[2] += k * d.x * d.z;
                s[3] += k * d.y * d.y; s[4] += k * d.y * d.z; s[5] += k * d.z * d.z;
            }
            const Spread f = spread(s);
            if (f.b < 0.02f * f.c || f.b < 2 * f.a) {
                // All in a line, or in a lump: that fixes one direction at most.
                const Vec across = best - f.most * best.dot(f.most);
                if (f.b < 0.02f * f.c && across.len() > 0.1f) best = across * (1 / across.len());
                if (level(ch, col)) best = {0, 0, 1};
                break;
            }
            best = f.least;
            // Once more without the points that do not lie on that plane
            const float off = 2 * NOISE + 0.005f * r;
            for (int i = 0; i < n; ++i) {
                const float e = (near[i] - mean).dot(best) / off;
                w[i] /= 1 + e * e * e * e;
            }
        }
        return best.dot(dir) > 0 ? best * -1.0f : best;
    }

private:
    static bool same_surface(const Sample& a, const Sample& b) {
        const float ra = a.p.len(), rb = b.p.len(), gap = (a.p - b.p).len();
        const float apart = std::sqrt(std::max(0.0f, 2 - 2 * a.p.dot(b.p) / (ra * rb)));
        return gap < 0.5f && std::fabs(ra - rb) < 0.05f + 2 * apart * std::min(ra, rb);
    }

    // Along a flat surface it is one over the distance that changes evenly with the angle.
    bool make(int ch, int col, const Sample& a, const Sample& b, float t) {
        Sample& s = samples[(size_t)ch * columns + wrap(col)];
        if (s.beyond) return false;
        const float ra = a.p.len(), rb = b.p.len();
        const Vec d = a.p * ((1 - t) / ra) + b.p * (t / rb);
        s.p = d * (1 / (d.len() * ((1 - t) / ra + t / rb)));
        s.refl = (uint8_t)std::lround(a.refl * (1 - t) + b.refl * t);
        return s.ok = s.made = true;
    }

    // Seen at a low angle, the floor is metres further away for the next channel, too far to be taken
    // for a neighbour. But it is just as high.
    bool level(int ch, int col) const {
        const Vec p = at(ch, col).p;
        for (int c : {ch - 1, ch + 1}) {
            if (c < 0 || c >= CHANNELS) continue;
            const Sample& s = at(c, col + ahead[ch] - ahead[c]);
            const Vec d = s.p - p;
            if (s.ok && d.len() > 0.5f && std::fabs(d.z) < 0.03f + 0.02f * d.len()) return true;
        }
        return false;
    }

    int wrap(int col) const { return ((col % columns) + columns) % columns; }
};

// Remembers what the viewer has been sent. The sensor stands still and sees the same places five
// times a second, so each voxel is sent once per turn until it has had PASSES points: enough to
// average the noise and to count as fully covered in the viewer.
class Sieve {
public:
    static constexpr int PASSES = 3;
    static constexpr int BUDGET = 2500;  // points per turn, or the first turn would stall the viewer
    static constexpr int LARGEST_MM = 400;

    explicit Sieve(int smallest_mm = 50) { reset(smallest_mm); }

    void reset(int smallest_mm) {
        voxel_mm = smallest_mm;
        near_mm = smallest_mm * 30;  // up to here the next column is well within a voxel
        levels = 1;
        while (smallest_mm << levels <= LARGEST_MM) ++levels;
        seen_.clear();
    }
    void forget() { seen_.clear(); }

    std::vector<Point> take(const Turn& t) {
        std::vector<Point> out;
        ++turn_;
        if (t.columns == 0) return out;
        // Hopping around the circle, so that the whole of it fills in at the same rate
        int hop = std::max(1, (int)(t.columns * 0.381966));
        while (std::gcd(hop, t.columns) != 1) ++hop;
        for (int k = 0; k < t.columns; ++k) {
            start_ = (start_ + hop) % t.columns;
            for (int ch = 0; ch < CHANNELS; ++ch) {
                const Sample& s = t.at(ch, start_);
                if (!s.ok || !claim(s.p)) continue;
                out.push_back({s.p, t.normal(ch, start_), s.refl});
            }
            if ((int)out.size() >= BUDGET) break;
        }
        return out;
    }

    int voxel_mm = 0, near_mm = 0, levels = 1;

private:
    int level(float range) const {  // mirror of voxel_at in protocol.gd
        int l = 0;
        while (l < levels - 1 && range * 1000 > (float)near_mm * (1 << l)) ++l;
        return l;
    }

    struct Seen { uint32_t turn = 0; uint8_t points = 0; };
    std::unordered_map<uint64_t, Seen> seen_;
    uint32_t turn_ = 0;
    int start_ = 0;

    bool claim(Vec p) {
        const int l = level(p.len());
        const float size = voxel_mm * 0.001f * (1 << l);
        auto cell = [&](float v) { return (uint64_t)((int)std::floor(v / size) + (1 << 19)) & 0xFFFFF; };
        Seen& s = seen_[cell(p.x) | cell(p.y) << 20 | cell(p.z) << 40 | (uint64_t)l << 60];
        if (s.points >= PASSES || s.turn == turn_) return false;
        s.turn = turn_;
        ++s.points;
        return true;
    }
};

// A whole turn, ready to be drawn in place of the one before: every array is laid out as Godot wants
// it, in its axes (x right, y up, z backward), so that the viewer only has to pass them on.
struct Picture {
    static constexpr int INSTANCE = 20;  // floats per point in a MultiMesh buffer
    static constexpr float FILL = 0.9f;  // a cube's part of the way to the next point in its row
    std::vector<float> pos, nrm, range, uv, uv2, instances;
    std::vector<int32_t> triangles, lines;
    std::vector<uint8_t> refl;
    size_t down = 0;  // the first this many lines go from a point to the one below it
    float nearest = 0, furthest = 0;

    explicit Picture(const Turn& t) {
        const int cols = t.columns;
        std::vector<int32_t> index(t.samples.size(), -1);
        std::vector<Vec> at;
        // Those made up come last and count as never scanned, which is how the viewer knows them.
        for (const bool made : {false, true}) for (int ch = 0; ch < CHANNELS; ++ch) for (int col = 0; col < cols; ++col) {
            const Sample& s = t.at(ch, col);
            if (!s.ok || s.made != made) continue;
            const float passes = made ? 0 : Sieve::PASSES;
            index[(size_t)ch * cols + col] = (int32_t)at.size();
            const Vec p = godot(s.p), n = godot(t.normal(ch, col));
            const float r = p.len();
            // As points in a row get further apart with distance, so grows the cube. It faces the
            // scanner, or its corners would reach into the next one.
            const float out = std::max(std::hypot(p.x, p.z), 1e-6f), size = out * 6.2832f / cols * FILL;
            const float c = -p.z / out * size, sn = p.x / out * size;
            nearest = at.empty() ? r : std::min(nearest, r);
            furthest = std::max(furthest, r);
            at.push_back(p);
            put(pos, {p.x, p.y, p.z});
            put(nrm, {n.x, n.y, n.z});
            range.push_back(r);
            refl.push_back(s.refl);
            put(uv, {r, s.refl / 255.0f});
            put(uv2, {r * 6.2832f / cols, passes});  // size of a mesh cell; nothing left to scan
            put(instances, {c, 0, -sn, p.x, 0, size, 0, p.y, sn, 0, c, p.z,
                            n.x * 0.5f + 0.5f, n.y * 0.5f + 0.5f, n.z * 0.5f + 0.5f, 1,
                            r, (float)s.refl, passes, 1});
        }
        // Neighbours in the turn are neighbours in the room, unless one is well behind the other.
        auto id = [&](int ch, int col) { return index[(size_t)ch * cols + ((col % cols) + cols) % cols]; };
        auto joined = [&](int a, int b) {
            if (a < 0 || b < 0) return false;
            const float ra = range[a], rb = range[b];
            const float apart = std::sqrt(std::max(0.0f, 2 - 2 * at[a].dot(at[b]) / (ra * rb)));
            if (std::fabs(ra - rb) < 0.05f + 4 * apart * std::min(ra, rb)) return true;
            // Seen at a low angle, the next row on a floor is far behind, but as high and as level.
            const Vec d = at[a] - at[b];
            return std::fabs(nrm[3 * a + 1]) > 0.9f && std::fabs(nrm[3 * b + 1]) > 0.9f
                && std::fabs(d.y) < 0.03f + 0.02f * d.len();
        };
        std::vector<int32_t> others;
        std::vector<uint8_t> drawn(t.samples.size());  // which of a sample's three lines are
        auto line = [&](int which, int ch, int col, int a, int b) {
            uint8_t& d = drawn[(size_t)ch * cols + ((col % cols) + cols) % cols];
            if (d & which) return;
            d |= (uint8_t)which;
            std::vector<int32_t>& to = which == 2 ? lines : others;
            to.push_back(a);
            to.push_back(b);
        };
        for (int ch = 0; ch + 1 < CHANNELS; ++ch) for (int col = 0; col < cols; ++col) {
            const int under = col + t.ahead[ch] - t.ahead[ch + 1];
            const int a = id(ch, col), b = id(ch, col + 1), c = id(ch + 1, under), d = id(ch + 1, under + 1);
            if (!joined(b, c)) continue;
            if (joined(a, b) && joined(a, c)) {
                triangle(at, a, b, c);
                line(1, ch, col, a, b); line(2, ch, col, a, c); line(4, ch, col, b, c);
            }
            if (joined(b, d) && joined(c, d)) {
                triangle(at, b, d, c);
                line(2, ch, col + 1, b, d); line(1, ch + 1, under, c, d); line(4, ch, col, b, c);
            }
        }
        down = lines.size() / 2;
        lines.insert(lines.end(), others.begin(), others.end());
    }

private:
    static Vec godot(Vec v) { return {v.x, v.z, -v.y}; }
    static void put(std::vector<float>& to, std::initializer_list<float> v) { to.insert(to.end(), v); }

    // Godot takes clockwise for the front, which is the side the scanner is on.
    void triangle(const std::vector<Vec>& at, int a, int b, int c) {
        const Vec p = at[a], u = at[c] - p, v = at[b] - p;
        const Vec cross{u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x};
        if (cross.dot(p) > 0) std::swap(b, c);
        triangles.push_back(a);
        triangles.push_back(b);
        triangles.push_back(c);
    }
};
