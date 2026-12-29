// Checks turn.h on a made-up room with the SR18's own angles, noise included.  ./build/test_turn
#include "turn.h"
#include <chrono>
#include <cstdio>
#include <random>

static int fails = 0;
static void check(bool ok, const char* what) { std::printf("  %s  %s\n", ok ? "ok  " : "FAIL", what); fails += !ok; }

static const float V[18] = {40.08f, 37.18f, 34.43f, 31.74f, 29.07f, 26.41f, 23.75f, 21.10f, 18.46f,
                            15.82f, 13.19f, 10.56f, 7.92f, 5.28f, 2.64f, -0.01f, -4.01f, -7.99f};
static const float D2R = 0.0174532925f;

// 6 x 8 m, floor 0.6 m below the sensor and ceiling 2 m above it
static float room(Vec d, Vec& n) {
    float best = 1e9f;
    auto wall = [&](float dist, float along, Vec inward) {
        if (along > 1e-6f && dist / along < best) { best = dist / along; n = inward; }
    };
    wall(3, d.x, {-1, 0, 0}); wall(3, -d.x, {1, 0, 0});
    wall(4, d.y, {0, -1, 0}); wall(4, -d.y, {0, 1, 0});
    wall(2, d.z, {0, 0, -1}); wall(0.6f, -d.z, {0, 0, 1});
    return best;
}

int main() {
    std::mt19937 rng(1);
    std::normal_distribution<float> noise(0, 0.01f);
    float h[18];
    for (int c = 0; c < 18; ++c) h[c] = c < 16 ? 0.35f : 7.3f;
    Turn t;
    t.columns = 600;
    t.setAngles(h, 600);
    check(t.ahead[0] == 0 && t.ahead[17] == 12, "the lowest channels look 12 columns ahead");
    std::vector<Vec> truth(18 * 600);
    auto measure = [&] {
        t.samples.assign(18 * 600, {});
        for (int c = 0; c < 18; ++c) for (int k = 0; k < 600; ++k) {
            const float az = (k * 0.6f + h[c]) * D2R, el = V[c] * D2R;
            const Vec d{std::cos(el) * std::sin(az), std::cos(el) * std::cos(az), std::sin(el)};
            const float r = room(d, truth[c * 600 + k]);
            t.samples[c * 600 + k] = {d * (r + noise(rng)), 100, true};
        }
    };
    measure();
    int good = 0, back = 0;
    for (int c = 0; c < 18; ++c) for (int k = 0; k < 600; ++k) {
        const Vec n = t.normal(c, k);
        good += n.dot(truth[c * 600 + k]) > std::cos(20 * D2R);
        back += n.dot(t.at(c, k).p) > 0;
        if (std::fabs(n.len() - 1) > 1e-3f) ++fails;
    }
    std::printf("  %.1f%% of the surface directions within 20 degrees\n", good / 108.0);
    check(good > 0.9 * 10800, "surfaces face the way they should");
    check(back == 0, "and all of them the scanner");

    Sieve s(50);
    check(s.near_mm == 1500 && s.levels == 4, "voxels of 50 to 400 mm");
    std::vector<size_t> sent;
    size_t sum = 0;
    float around[4] = {};
    for (int i = 0; i < 60; ++i) {
        measure();
        auto out = s.take(t);
        if (i == 0) for (auto& p : out) around[(p.p.x > 0) + 2 * (p.p.y > 0)] += 1.0f / out.size();
        sent.push_back(out.size());
        sum += out.size();
    }
    std::printf("  sent: %zu in turn 1, %zu in turn 60, %zu in all of 648000\n", sent[0], sent[59], sum);
    check(sent[0] <= Sieve::BUDGET + 18, "the first turn is kept within the budget");
    check(*std::min_element(around, around + 4) > 0.15f, "and covers all sides");
    check(sent[59] < 200, "a place that is known is not sent again");
    t.samples[5 * 600 + 300].p = t.samples[5 * 600 + 300].p * 12;
    check(t.alone(5, 300) && !t.alone(5, 302) && !t.alone(9, 100), "a stray point is told from a surface");
    t.drop_strays();
    check(!t.at(5, 300).ok && t.at(5, 302).ok, "and dropped");
    s.forget();
    check(s.take(t).size() > 2000, "until it is cleared");

    measure();
    const auto before = std::chrono::steady_clock::now();
    const Picture all(t);
    const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - before).count();
    const size_t n = all.range.size();
    check(n == 10800 && all.pos.size() == 3 * n && all.instances.size() == 20 * n && all.uv2.size() == 2 * n,
          "a whole turn has every point");
    // A closed band of 17 x 600 cells: two triangles each, and three lines plus the last row's
    std::printf("  %zu triangles, %zu lines, made in %.1f ms\n", all.triangles.size() / 3, all.lines.size() / 2, ms);
    check(all.triangles.size() / 3 > 0.97 * 20400 && all.triangles.size() / 3 <= 20400, "in one surface all around");
    check(all.lines.size() / 2 <= 3 * 10200 + 600, "with each line drawn once");
    int away = 0;
    auto v3 = [&](const std::vector<float>& a, int i) { return Vec{a[3 * i], a[3 * i + 1], a[3 * i + 2]}; };
    for (size_t i = 0; i < all.triangles.size(); i += 3) {
        const Vec p = v3(all.pos, all.triangles[i]), q = v3(all.pos, all.triangles[i + 1]) - p,
                  r = v3(all.pos, all.triangles[i + 2]) - p;
        const Vec front{r.y * q.z - r.z * q.y, r.z * q.x - r.x * q.z, r.x * q.y - r.y * q.x};
        away += front.dot(p) > 0;
    }
    check(away == 0, "whose front is towards the scanner");
    // Two cubes facing the same way overlap when they are closer than their width along every axis.
    int overlaps = 0, sideways = 0;
    for (size_t i = 0; i < n; ++i) {
        const float* m = &all.instances[20 * i];
        const float size = m[5];
        const Vec right{m[0] / size, m[4] / size, m[8] / size}, back{m[2] / size, m[6] / size, m[10] / size};
        const Vec p = v3(all.pos, (int)i);
        sideways += std::fabs(right.dot(p)) > 0.001f * p.len() || back.dot(p) > 0;
        if (i % 600 == 599) continue;  // the next one is in another row
        const Vec d = v3(all.pos, (int)i + 1) - p;
        overlaps += std::fabs(d.dot(right)) < 0.98f * size && std::fabs(d.y) < size && std::fabs(d.dot(back)) < size;
    }
    std::printf("  %d of %zu cubes overlap the next, %d do not face the scanner\n", overlaps, n, sideways);
    check(overlaps < (int)n / 50, "cubes in a row stand apart");
    check(sideways == 0, "and face the scanner");
    check(all.nearest > 0.5f && all.furthest < 6, "and its nearest and furthest point");
    check(std::fabs(v3(all.pos, 0).y - 2) < 0.1f && v3(all.pos, 0).z < -2 && v3(all.nrm, 0).y < -0.8f,
          "the ceiling ahead is up, in front and faces down in Godot's axes");
    // Holes: 8 columns, 40 columns, 8 columns through which something further away was seen, and one row
    measure();
    auto gone = [&](int ch, int from, int count, bool beyond) {
        for (int k = from; k < from + count; ++k) { Sample& x = t.samples[ch * 600 + k]; x.ok = false; x.beyond = beyond; }
    };
    for (int ch = 4; ch < 7; ++ch) { gone(ch, 100, 8, false); gone(ch, 200, 40, false); gone(ch, 300, 8, true); }
    gone(10, 400, 100, false);
    gone(8, 598, 2, false); gone(8, 0, 3, false);  // across the seam of the circle
    const std::vector<Sample> holes = t.samples;
    const int made = t.fill_holes();
    int filled = 0, off = 0;
    for (int c = 0; c < 18; ++c) for (int k = 0; k < 600; ++k) {
        if (holes[c * 600 + k].ok || !t.at(c, k).ok) continue;
        ++filled;
        Vec n;
        const Vec p = t.at(c, k).p;
        off += std::fabs(room(p * (1 / p.len()), n) - p.len()) > 0.08f;
    }
    std::printf("  %d made up, %d of them more than 8 cm off\n", made, off);
    check(made == filled && t.at(5, 104).ok && t.at(10, 450).ok && t.at(8, 599).ok && t.at(8, 1).ok, "small holes are closed");
    check(!t.at(5, 220).ok, "a large one stays open");
    check(!t.at(5, 303).ok, "and so does one with something behind it");
    check(off < made / 20, "what fills them lies on the wall");
    const Picture closed(t);
    const size_t all_points = closed.range.size();
    size_t last = all_points;
    while (last > 0 && closed.uv2[2 * last - 1] == 0) --last;
    check(all_points - last == (size_t)made && closed.uv2[1] > 0, "and comes last, marked as made up");
    t.samples.assign(18 * 600, {});
    check(t.fill_holes() == 0, "and nothing comes from nothing");
    check(s.take(t).empty() && Picture(t).triangles.empty(), "nothing hit, nothing sent");
    std::printf(fails ? "FAILED %d\n" : "PASSED\n", fails);
    return fails;
}
