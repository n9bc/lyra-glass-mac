// Lyra — lyra::core::Json: a JSON value (null, bool, number, string, array,
// object) with typed reads, parse and dump (ticket 04, qt-free-engine).
// The interface is Qt-free; parse and dump go through QJsonDocument for now,
// so the text matches what the engine already stores (compact: keys sorted,
// no spaces, whole numbers without a fraction, UTF-8 kept as is).
//
// Numbers are doubles, as in JSON: integers are exact up to 2^53.
// Lookups never throw: a missing key, an index past the end or a lookup on
// the wrong type gives a null value, and typed reads give their default.
#pragma once

#include <cstddef>
#include <map>
#include <optional>
#include <string>
#include <string_view>
#include <variant>
#include <vector>

namespace lyra::core {

class Json {
public:
    enum class Type { Null, Bool, Number, String, Array, Object };
    enum class Format { Compact, Indented };
    using Array  = std::vector<Json>;
    using Object = std::map<std::string, Json>;   // sorted keys, as stored

    struct ParseError {
        std::string message;
        std::size_t offset = 0;   // byte offset into the parsed text
    };

    Json() = default;             // null
    Json(std::nullptr_t) {}
    Json(bool b) : v_(b) {}
    Json(int n) : v_(static_cast<double>(n)) {}
    Json(long long n) : v_(static_cast<double>(n)) {}
    Json(double n) : v_(n) {}
    Json(const char *s) : v_(std::string(s)) {}
    Json(std::string s) : v_(std::move(s)) {}
    Json(Array a) : v_(std::move(a)) {}
    Json(Object o) : v_(std::move(o)) {}

    Type type() const { return static_cast<Type>(v_.index()); }
    bool isNull() const   { return type() == Type::Null; }
    bool isBool() const   { return type() == Type::Bool; }
    bool isNumber() const { return type() == Type::Number; }
    bool isString() const { return type() == Type::String; }
    bool isArray() const  { return type() == Type::Array; }
    bool isObject() const { return type() == Type::Object; }

    bool toBool(bool def = false) const;
    double toDouble(double def = 0.0) const;
    // A whole number in range, else `def` (QJsonValue's rule).
    int toInt(int def = 0) const;
    long long toInt64(long long def = 0) const;
    std::string toString(std::string def = {}) const;
    // Empty when this is not an array / object.
    const Array &toArray() const;
    const Object &toObject() const;

    // Null when absent, out of range or not an object / array.
    const Json &operator[](std::string_view key) const;
    const Json &operator[](std::size_t index) const;
    const Json &operator[](int index) const { return (*this)[static_cast<std::size_t>(index)]; }
    bool contains(std::string_view key) const;

    // Any JSON value at the top level, scalars included.
    static std::optional<Json> parse(std::string_view utf8, ParseError *error = nullptr);
    std::string dump(Format format = Format::Compact) const;

    friend bool operator==(const Json &a, const Json &b) { return a.v_ == b.v_; }
    friend bool operator!=(const Json &a, const Json &b) { return !(a == b); }

private:
    // Index order matches Type.
    std::variant<std::monostate, bool, double, std::string, Array, Object> v_;
};

} // namespace lyra::core
