// Offline test for lyra::core::Json (src/core/Json.h): building values,
// typed reads with defaults, lookup misses, parse (scalars too), errors,
// escapes and UTF-8, number rules, and the compact output format the stored
// JSON already uses (QJsonDocument::Compact: sorted keys, no spaces).
// Pure: no event loop.
//   build: cmake --build build --target test_core_json
//   run:   build/test_core_json   (or ctest -R '^core_json$')
#include "core/Json.h"

#include <cstdio>
#include <string>

using lyra::core::Json;

static int g_failures = 0;

static void check(const char *name, bool ok)
{
    std::printf("  %-66s %s\n", name, ok ? "PASS" : "FAIL");
    if (!ok) ++g_failures;
}

static void buildAndDumpCompact()
{
    const Json j = Json::Object{
        {"b", Json::Array{true, nullptr, 1.5, "x"}},
        {"a", 1},
    };
    check("dump: compact, keys sorted, ints without a fraction",
          j.dump() == R"({"a":1,"b":[true,null,1.5,"x"]})");
    check("dump: empty object", Json(Json::Object{}).dump() == "{}");
    check("dump: empty array", Json(Json::Array{}).dump() == "[]");
    check("dump: scalars", Json().dump() == "null" && Json(false).dump() == "false"
                               && Json(-2).dump() == "-2" && Json("hi").dump() == R"("hi")");
    const std::string ind = j.dump(Json::Format::Indented);
    check("dump: indented has line breaks", ind.find('\n') != std::string::npos);
    auto back = Json::parse(ind);
    check("dump: indented parses back equal", back && *back == j);
}

static void typedReadsAndDefaults()
{
    auto j = Json::parse(R"({"n":14214900,"f":0.5,"s":"USB","t":true,"z":null,
                             "a":[1,2,3],"o":{"k":"v"}})");
    check("parse: object ok", j.has_value() && j->isObject());
    if (!j) return;
    const Json &v = *j;
    check("read: int", v["n"].toInt() == 14214900);
    check("read: double", v["f"].toDouble() == 0.5);
    check("read: string", v["s"].toString() == "USB");
    check("read: bool", v["t"].toBool());
    check("read: null type", v["z"].isNull() && v["z"].type() == Json::Type::Null);
    check("read: array size and items", v["a"].toArray().size() == 3 && v["a"][2].toInt() == 3);
    check("read: nested object", v["o"]["k"].toString() == "v");
    check("read: contains", v.contains("s") && !v.contains("nope"));
    check("miss: absent key is null", v["nope"].isNull());
    check("miss: index past the end is null", v["a"][9].isNull());
    check("miss: key on a non-object is null", v["s"]["k"].isNull());
    check("miss: chained miss stays null", v["nope"]["deeper"][0].isNull());
    check("default: wrong type gives the default",
          v["s"].toInt(7) == 7 && v["n"].toString("d") == "d" && v["n"].toBool(true));
    check("default: absent key gives the default", v["nope"].toDouble(2.5) == 2.5);
    check("default: non-array gives an empty array", v["s"].toArray().empty());
    check("default: non-object gives an empty object", v["a"].toObject().empty());
}

// toInt / toInt64 follow QJsonValue: a whole number in range, else default.
static void integerRules()
{
    check("int: 3.0 is 3", Json(3.0).toInt(-1) == 3);
    check("int: 3.5 gives the default", Json(3.5).toInt(-1) == -1);
    check("int: beyond int range gives the default", Json(1e12).toInt(-1) == -1);
    check("int64: 1e12 fits", Json(1e12).toInt64(-1) == 1000000000000LL);
    check("int64: 10 GHz transverter frequency",
          Json(static_cast<long long>(10368100000LL)).toInt64() == 10368100000LL);
    auto big = Json::parse("9007199254740992");
    check("int64: 2^53 round trips", big && big->toInt64() == 9007199254740992LL
                                         && big->dump() == "9007199254740992");
    check("number: 1 equals 1.0", Json(1) == Json(1.0));
}

static void scalarsAndErrors()
{
    auto n = Json::parse("42");
    check("parse: top-level number", n && n->toInt() == 42);
    auto s = Json::parse(R"("hi")");
    check("parse: top-level string", s && s->toString() == "hi");
    auto t = Json::parse(" true ");
    check("parse: top-level bool with spaces", t && t->toBool());
    auto z = Json::parse("null");
    check("parse: top-level null", z && z->isNull());
    for (const char *bad : {"", "{", "[1,]", "{\"a\" 1}", "tru", "[1] x"}) {
        Json::ParseError err;
        auto r = Json::parse(bad, &err);
        std::string name = std::string("parse error: `") + bad + "` rejected with a message";
        check(name.c_str(), !r && !err.message.empty());
    }
}

static void stringsAndUtf8()
{
    const std::string raw = "a\"b\\c\n\td";
    const Json j(raw);
    check("escape: dump", j.dump() == R"("a\"b\\c\n\td")");
    auto back = Json::parse(j.dump());
    check("escape: round trip", back && back->toString() == raw);
    auto e = Json::parse(R"("café")");
    check("utf8: \\u escape decodes to UTF-8", e && e->toString() == "caf\xc3\xa9");
    check("utf8: dump keeps UTF-8 bytes", Json("caf\xc3\xa9").dump() == "\"caf\xc3\xa9\"");
    check("utf8: object key", Json(Json::Object{{"\xc3\xa9", 1}}).dump() == "{\"\xc3\xa9\":1}");
}

// The shape of a stored macro list (Settings `cw.macros`), as QJsonDocument
// wrote it: parsing and dumping it again gives the same bytes.
static void storedShapeRoundTrips()
{
    const std::string stored =
        R"([{"fkey":1,"name":"CQ","text":"CQ CQ DE {MYCALL} K","user":false},)"
        R"({"fkey":2,"name":"Hers","text":"{CALL}","user":true}])";
    auto j = Json::parse(stored);
    check("stored: parses", j && j->isArray() && j->toArray().size() == 2);
    check("stored: dumps back byte-identical", j && j->dump() == stored);
    check("stored: reads a field", j && (*j)[1]["user"].toBool());
}

int main()
{
    std::printf("lyra::core::Json\n");
    buildAndDumpCompact();
    typedReadsAndDefaults();
    integerRules();
    scalarsAndErrors();
    stringsAndUtf8();
    storedShapeRoundTrips();
    std::printf("%s (%d failure%s)\n", g_failures ? "FAILED" : "OK",
                g_failures, g_failures == 1 ? "" : "s");
    return g_failures ? 1 : 0;
}
