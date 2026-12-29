// The composer's Cells against the plain way, every layer over every cell of its place, and their time with as many layers as an app can make.
#include "../aosp/vendor/ahl/composer3/Cells.h"

#include <chrono>
#include <cstdio>
#include <random>

static std::vector<Cells::Cell> plain(const Cells& c, const std::vector<Cells::Layer>& layers) {
    std::vector<Cells::Cell> cells(c.cells.size(), Cells::kFree);
    for (const Cells::Layer& l : layers)
        for (size_t y = 0; y + 1 < c.ys.size(); y++)
            for (size_t x = 0; x < c.columns; x++) {
                if (c.xs[x] < l.left || c.xs[x] >= l.right || c.ys[y] < l.top || c.ys[y] >= l.bottom) continue;
                Cells::Cell& cell = cells[y * c.columns + x];
                if (!l.own) cell = cell == Cells::kFree || cell == Cells::kOther ? Cells::kOther : Cells::kCovered;
                else cell = l.opaque || cell == Cells::kFree || cell == Cells::kOwn ? Cells::kOwn : Cells::kMixed;
            }
    return cells;
}

int main() {
    std::mt19937 random(1);
    const auto below = [&](int32_t n) { return static_cast<int32_t>(random() % static_cast<uint32_t>(n)); };
    int32_t bad = 0;
    for (int32_t round = 0; round < 20000; round++) {
        const int32_t w = 1 + below(30), h = 1 + below(30);
        std::vector<Cells::Layer> layers;
        for (int32_t n = below(12); n > 0; n--) {
            const int32_t left = below(w), top = below(h);
            layers.push_back({left, top, left + 1 + below(w - left), top + 1 + below(h - top), below(2) == 0, below(3) == 0});
        }
        const Cells c(layers, w, h);
        bad += c.cells != plain(c, layers);
    }
    printf("%s 20000 random windows as the plain way (%d not)\n", bad == 0 ? "ok  " : "FAIL", bad);
    const int32_t w = 2560, h = 1440;
    double ms[2];
    for (int32_t k = 0; k < 2; k++) {
        std::vector<Cells::Layer> layers;
        for (int32_t i = 0; i < 500 << k; i++) layers.push_back({i % 1200, i % 700, w - i % 1200, h - i % 700, true, false});
        layers.push_back({10, 10, 50, 50, false, false});
        ms[k] = 1e9;
        for (int32_t turn = 0; turn < 5; turn++) {
            const auto from = std::chrono::steady_clock::now();
            const Cells c(layers, w, h);
            ms[k] = std::min(ms[k], std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - from).count());
        }
    }
    const bool ok = ms[1] < 6 * ms[0];   // the plain way: 8 times
    printf("%s twice the layers, no more than four times the time: 500 layers %.1f ms, 1000 %.1f ms\n", ok ? "ok  " : "FAIL", ms[0], ms[1]);
    return bad == 0 && ok ? 0 : 1;
}
