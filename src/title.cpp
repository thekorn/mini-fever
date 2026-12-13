#include "imgui.h"
#include <cmath>
#include <initializer_list>

namespace {
constexpr ImU32 ink = IM_COL32(9, 24, 40, 255);
constexpr ImU32 white = IM_COL32(237, 246, 255, 255);
constexpr ImU32 coral = IM_COL32(255, 121, 97, 255);
constexpr ImU32 mint = IM_COL32(64, 220, 177, 255);
constexpr ImU32 light = IM_COL32(255, 207, 124, 255);

// Center the artwork on a 720-unit canvas, extending the landscape to the edges.
struct Poster {
    ImDrawList *draw = ImGui::GetBackgroundDrawList();
    ImVec2 size = ImGui::GetIO().DisplaySize;
    float scale = fminf(size.x / 960, size.y / 720);
    float edge = size.x / (2 * scale);
    float time = ImGui::GetTime();

    ImVec2 point(float x, float y) const {
        return {size.x / 2 + x * scale, size.y / 2 + (y - 360) * scale};
    }
    void box(float x, float y, float w, float h, ImU32 color, float radius = 0) {
        draw->AddRectFilled(point(x, y), point(x + w, y + h), color, radius * scale);
    }
    void dot(float x, float y, float r, ImU32 color) {
        draw->AddCircleFilled(point(x, y), r * scale, color);
    }
    void line(float x, float y, float u, float v, float width, ImU32 color) {
        draw->AddLine(point(x, y), point(u, v), color, width * scale);
    }

    void bay() {
        const ImU32 dusk = IM_COL32(72, 132, 164, 255);
        const ImU32 sea = IM_COL32(33, 81, 107, 255);
        draw->AddRectFilledMultiColor({0, 0}, point(edge, 490), ink, ink, dusk, dusk);
        draw->AddRectFilledMultiColor(point(-edge, 490), size, sea, sea, ink, ink);
        unsigned seed = 42;
        auto random = [&]() { seed = seed * 1664525 + 1013904223; return (seed >> 16) / 65536.f; };
        for (int i = 0; i < 175; ++i) {
            float x = (2 * random() - 1) * edge, y = random() * 395;
            if (fabsf(x) > 345 || y < 90 || y > 265)
                dot(x, y, .5f + random(), IM_COL32(214, 241, 255, 145));
        }
        for (int r = 132; r > 33; r -= 5) dot(414, 144, r, IM_COL32(255, 235, 188, 4));
        dot(414, 144, 33, IM_COL32(255, 235, 188, 255));

        // Overlapping ridges leave a valley around the departure button.
        for (int layer = 0; layer < 3; ++layer) {
            const ImU32 colors[] = {IM_COL32(48, 94, 130, 255), IM_COL32(30, 69, 99, 255), IM_COL32(18, 47, 70, 255)};
            ImVec2 last{};
            for (float x = -edge; x < edge + 30; x += 30) {
                float y = 426 + layer * 35 - fminf(1, fabsf(x) / 480) *
                    (148 - layer * 24 + 42 * sinf(x / 69 + layer * 4) + random() * 37);
                if (x > -edge) draw->AddQuadFilled(last, point(x, y), point(x, 500), point(x - 30, 500), colors[layer]);
                last = point(x, y);
            }
        }
        for (float x = -edge; x < edge; x += 19) {
            float h = 6 + random() * 48;
            box(x, 500 - h, 18, h, ink);
            for (int j = 0; j < 3; ++j)
                for (int k = 8; k < h; k += 7)
                    if (random() > .64f) box(x + 3 + j * 5, 500 - k, 2, 3, random() > .3f ? light : white);
            for (int j = 0; j < 12; ++j) {
                float y = 501 + random() * 215;
                box(x + 6 * sinf(time + y), y, 3 + random() * 18, 1.5f, IM_COL32(131, 208, 231, 45));
            }
        }
    }

    void railway() {
        const ImU32 steel = IM_COL32(38, 64, 85, 255);
        for (float x = -ceilf(edge / 176) * 176; x < edge + 88; x += 176) {
            box(x - 12, 549, 24, 121, ink);
            box(x - 19, 650, 38, 20, ink);
            box(x - 21, 670, 42, 4, steel);
            draw->PathLineTo(point(x + 12, 554));
            draw->PathLineTo(point(x + 164, 554));
            for (int i = 0; i <= 32; ++i) {
                float a = i * 3.14159265f / 32;
                draw->PathLineTo(point(x + 88 + 76 * cosf(a), 632 - 66 * sinf(a)));
            }
            draw->PathFillConcave(ink);
        }
        box(-edge, 540, edge * 2, 16, ink);
        box(-edge, 540, edge * 2, 3, IM_COL32(124, 171, 190, 255));
        box(-edge, 548, edge * 2, 3, steel);

        constexpr float cabWidth = 46;
        const float nose = fmodf(time * 72 + edge + 162, edge * 2 + 615 + cabWidth) - edge;
        const float cab = nose - cabWidth;
        for (int i = 0; i < 5; ++i) {
            float x = cab - 115 - i * 120;
            draw->AddRectFilled(point(x, 502), point(x + 115, 534), i ? white : coral, 6 * scale,
                                i ? ImDrawFlags_RoundCornersAll : ImDrawFlags_RoundCornersLeft);
            box(x, 509, 115, 15, ink);
            for (int j = 0; j < 8; ++j) box(x + 5 + j * 13.5f, 512, 10, 9, light, 2);
            box(x, 527, 115, 5, coral);
            box(x - 5, 533, 120, 4, ink);
            for (int j : {11, 23, 91, 103}) dot(x + j, 536, 4, ink);
        }
        draw->PathLineTo(point(cab, 502));
        draw->PathLineTo(point(cab + 14, 502));
        draw->PathBezierQuadraticCurveTo(point(cab + 24, 502), point(cab + 32, 510));
        draw->PathLineTo(point(nose + 2, 526));
        draw->PathBezierQuadraticCurveTo(point(nose + 7, 534), point(nose - 2, 534));
        draw->PathLineTo(point(cab, 534));
        draw->PathFillConvex(coral);
        draw->AddQuadFilled(point(cab, 509), point(cab + 24, 509), point(cab + 39, 524), point(cab, 524), ink);
        draw->AddQuadFilled(point(cab + 6, 512), point(cab + 22, 512), point(cab + 31, 521), point(cab + 6, 521), light);
        box(cab, 524, cabWidth, 3, white);
        draw->AddRectFilledMultiColor(point(nose, 517), point(nose + 135, 539), IM_COL32(255, 209, 126, 110), 0, 0, IM_COL32(255, 209, 126, 110));
        dot(nose, 526, 5, light);
        dot(nose, 526, 3, white);
        for (float x : {-375.f, 375.f}) {
            box(x - 3, 455, 6, 86, ink);
            box(x - 10, 427, 20, 42, ink, 9);
            dot(x, 439, 6, steel);
            dot(x, 457, 18, IM_COL32(64, 220, 177, 28));
            dot(x, 457, 6, mint);
        }
    }

    void littleLocal(float offset) {
        constexpr ImU32 amber = IM_COL32(255, 198, 89, 255);
        constexpr ImU32 navy = IM_COL32(17, 34, 53, 255);
        constexpr float ratio = 1.18f;
        const float unit = ratio * scale;
        auto at = [&](float x, float y) { return point(-359 + x * ratio, 149 + y * ratio + offset); };
        for (auto p : {at(24,74), at(76,74), at(91,94), at(77,94), at(73,88), at(27,88), at(23,94), at(9,94)})
            draw->PathLineTo(p);
        draw->PathFillConcave(offset ? ink : white);
        draw->AddRectFilled(at(39,3), at(61,16), offset ? ink : amber);
        draw->AddRectFilled(at(13,12), at(87,55), offset ? ink : white, 21 * unit, ImDrawFlags_RoundCornersTop);
        draw->AddRectFilled(at(13,51), at(87,78), offset ? ink : coral, 16 * unit, ImDrawFlags_RoundCornersBottom);
        if (offset) return;

        draw->AddRectFilled(at(22,24), at(78,44), navy, 10 * unit, ImDrawFlags_RoundCornersTop);
        for (int side : {-1, 1}) {
            float x = 50 + side * 14;
            draw->AddBezierQuadratic(at(x - 4, 38), at(x, 30), at(x + 4, 38), white, 4 * unit);
            draw->AddCircleFilled(at(50 + side * 22, 63), 6 * unit, amber);
        }
        draw->AddBezierQuadratic(at(43,62), at(50,71), at(57,62), navy, 4 * unit);
    }

    // Slanted lettering on a ten-unit cap height, with a deep offset shadow.
    void wordmark() {
        constexpr float ratio = .86f;
        for (int shadow : {1, 0}) {
            littleLocal(shadow * 8 * ratio);
            float x = -316;
            for (char letter : "MINI FEVER") {
                ImU32 color = shadow ? ink : (x < -60 ? white : coral);
                auto shape = [&](std::initializer_list<ImVec2> path) {
                    for (auto p : path) draw->PathLineTo(point(65 + ratio * (x + p.x * 9 + (5 - p.y) * 1.7f),
                                                             208 + ratio * ((p.y - 5) * 10 + shadow * 8)));
                    draw->PathFillConcave(color);
                };
                switch (letter) {
                case 'M': shape({{0,0},{2.7,0},{4.5,4},{6.3,0},{9,0},{9,10},{6.4,10},{6.4,4.7},{4.5,8.5},{2.6,4.7},{2.6,10},{0,10}}); break;
                case 'I': shape({{0,0},{2.8,0},{2.8,10},{0,10}}); break;
                case 'N': shape({{0,0},{2.6,0},{5.4,5},{5.4,0},{8,0},{8,10},{5.4,10},{2.6,5},{2.6,10},{0,10}}); break;
                case 'F': shape({{0,0},{7,0},{7,2.3},{2.8,2.3},{2.8,4},{6,4},{6,6.3},{2.8,6.3},{2.8,10},{0,10}}); break;
                case 'E': shape({{0,0},{7,0},{7,2.3},{2.8,2.3},{2.8,3.9},{6.2,3.9},{6.2,6.1},{2.8,6.1},{2.8,7.7},{7,7.7},{7,10},{0,10}}); break;
                case 'V': shape({{0,0},{3,0},{4.3,6.7},{5.6,0},{8.6,0},{6,10},{2.6,10}}); break;
                case 'R':
                    shape({{0,0},{6.6,0},{8,1.4},{8,5},{6.4,6.4},{8.4,10},{5.2,10},{3.5,6.5},{2.8,6.5},{2.8,10},{0,10},{0,4.3},{5.2,4.3},{5.2,2.2},{0,2.2}});
                    shape({{0,2},{2.8,2},{2.8,5},{0,5}});
                    break;
                }
                x += letter == 'M' ? 90 : letter == 'I' ? 35 : letter == 'N' ? 81 : letter == ' ' ? 24 : letter == 'V' ? 85 : 71;
            }
        }
    }
};
}

bool drawTitle() {
    Poster p;
    if (p.scale <= 0) return false;
    p.bay();
    p.railway();
    p.wordmark();
    ImGui::SetNextWindowPos({0, 0});
    ImGui::SetNextWindowSize(p.size);
    ImGui::Begin("##title", nullptr, ImGuiWindowFlags_NoDecoration | ImGuiWindowFlags_NoBackground | ImGuiWindowFlags_NoMove);
    ImGui::SetCursorScreenPos(p.point(-124, 316));
    bool start = ImGui::InvisibleButton("Start Game", {248 * p.scale, 64 * p.scale});
    bool hover = ImGui::IsItemHovered();
    if (hover) ImGui::SetMouseCursor(ImGuiMouseCursor_Hand);
    float y = ImGui::IsItemActive() ? 352 : 348;
    p.box(-124, 322, 248, 64, ink, 14);
    p.box(-124, y - 32, 248, 64, hover ? white : mint, 14);
    ImGui::PushFont(nullptr, 28 * p.scale);
    const auto text = ImGui::CalcTextSize("Start Game");
    p.draw->AddText(p.point(-20 - text.x / (2 * p.scale), y - 14), ink, "Start Game");
    ImGui::PopFont();
    p.line(68, y, 91, y, 3, ink);
    for (int side : {-1, 1}) p.line(81, y + side * 10, 91, y, 3, ink);
    ImGui::End();
    return start;
}
