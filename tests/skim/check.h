// Minimal test helper for the CW Skim unit tests (plain executables, no framework).
#pragma once
#include <cstdio>
inline int g_fail = 0;
#define CHECK(cond) do { if (!(cond)) { std::printf("FAIL %s:%d  %s\n", __FILE__, __LINE__, #cond); ++g_fail; } } while (0)
#define TEST(name) static void name(); struct name##_reg { name##_reg() { tests().push_back({#name, name}); } } name##_inst; static void name()
#include <vector>
struct TestCase { const char* name; void (*fn)(); };
inline std::vector<TestCase>& tests() { static std::vector<TestCase> t; return t; }
inline int runAll() {
    for (auto& t : tests()) { int before = g_fail; t.fn(); std::printf("%s %s\n", g_fail == before ? "ok  " : "FAIL", t.name); }
    std::printf("%d failure(s)\n", g_fail);
    return g_fail ? 1 : 0;
}
