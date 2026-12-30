// Whose the parts of a window are where layers of several windows lie over each other: the cells between the layers' edges. An
// app may have thousands of layers: each cell is written a few times, however many lie over it.
#pragma once

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <vector>

struct Cells {
    // kCovered: a layer of another window over the window's own; kMixed: one below its own, which is not opaque: a picture of both
    enum Cell : uint8_t { kFree, kOwn, kCovered, kOther, kMixed };
    struct Layer {
        int32_t left, top, right, bottom;   // within the window
        bool own, opaque;
    };

    std::vector<int32_t> xs, ys;   // the edges
    std::vector<Cell> cells;       // row by row
    size_t columns = 0;

    bool mixed() const { return std::find(cells.begin(), cells.end(), kMixed) != cells.end(); }

    // layers: bottom to top, none empty, of a window of w x h
    Cells(const std::vector<Layer>& layers, int32_t w, int32_t h) : xs{0, w}, ys{0, h} {
        for (const Layer& l : layers) xs.insert(xs.end(), {l.left, l.right}), ys.insert(ys.end(), {l.top, l.bottom});
        for (auto* v : {&xs, &ys}) std::sort(v->begin(), v->end()), v->erase(std::unique(v->begin(), v->end()), v->end());
        columns = xs.size() - 1;
        const size_t rows = ys.size() - 1, n = layers.size();
        const auto at = [](const std::vector<int32_t>& v, int32_t x) { return static_cast<size_t>(std::lower_bound(v.begin(), v.end(), x) - v.begin()); };
        struct Place { size_t x0, y0, x1, y1; };
        std::vector<Place> places;
        for (const Layer& l : layers) places.push_back({at(xs, l.left), at(ys, l.top), at(xs, l.right), at(ys, l.bottom)});
        cells.resize(columns * rows, kFree);
        // of a row: over each cell the lowest and the highest own layer, the highest opaque own one and the highest of another window (from 1; 0: none)
        std::vector<size_t> lowest(columns), highest(columns), opaque(columns), other(columns), next(columns + 1);
        const auto fill = [&](std::vector<size_t>* to, size_t row, bool up, auto which) {
            std::fill(to->begin(), to->end(), 0);
            for (size_t x = 0; x <= columns; x++) next[x] = x;   // the first cell from here on that is not written
            const auto open = [&](size_t x) {
                while (next[x] != x) x = next[x] = next[next[x]];
                return x;
            };
            for (size_t k = 0; k < n; k++) {
                const size_t i = up ? k : n - 1 - k;
                const Place& p = places[i];
                if (row < p.y0 || row >= p.y1 || !which(layers[i])) continue;
                for (size_t x = open(p.x0); x < p.x1; x = open(x)) (*to)[x] = i + 1, next[x] = x + 1;
            }
        };
        for (size_t row = 0; row < rows; row++) {
            fill(&lowest, row, true, [](const Layer& l) { return l.own; });
            fill(&highest, row, false, [](const Layer& l) { return l.own; });
            fill(&opaque, row, false, [](const Layer& l) { return l.own && l.opaque; });
            fill(&other, row, false, [](const Layer& l) { return !l.own; });
            for (size_t x = 0; x < columns; x++)
                cells[row * columns + x] = lowest[x] == 0 ? (other[x] == 0 ? kFree : kOther)
                                           : other[x] <= opaque[x] ? kOwn : other[x] > highest[x] ? kCovered : kMixed;
        }
    }
};
