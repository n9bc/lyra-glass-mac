// Lyra — the settings store's shared conversions and MemoryStore (ticket 04).
// Pure C++: the conversions are the contract every adapter shares.
#include "core/SettingsStore.h"

#include <algorithm>
#include <cctype>
#include <charconv>
#include <cmath>
#include <limits>
#include <set>

namespace lyra::core {

namespace {

std::string lower(std::string s)
{
    for (char &c : s)
        c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return s;
}

// The whole string is one integer.
std::optional<long long> parseInt(const std::string &s)
{
    long long v = 0;
    const char *b = s.data();
    const char *e = s.data() + s.size();
    const auto r = std::from_chars(b, e, v);
    if (s.empty() || r.ec != std::errc() || r.ptr != e)
        return std::nullopt;
    return v;
}

// The whole string is one number.
std::optional<double> parseDouble(const std::string &s)
{
    double v = 0;
    const char *b = s.data();
    const char *e = s.data() + s.size();
    const auto r = std::from_chars(b, e, v);
    if (s.empty() || r.ec != std::errc() || r.ptr != e)
        return std::nullopt;
    return v;
}

std::string prefixOf(std::string_view group)
{
    return group.empty() ? std::string() : std::string(group) + '/';
}

} // namespace

std::optional<bool> SettingsStore::toBool(const SettingValue &v)
{
    if (auto b = std::get_if<bool>(&v)) return *b;
    if (auto i = std::get_if<long long>(&v)) return *i != 0;
    if (auto d = std::get_if<double>(&v)) return *d != 0.0;
    if (auto s = std::get_if<std::string>(&v)) {
        const std::string l = lower(*s);
        if (l == "true" || l == "1") return true;
        if (l == "false" || l == "0") return false;
    }
    return std::nullopt;
}

std::optional<long long> SettingsStore::toInt(const SettingValue &v)
{
    if (auto b = std::get_if<bool>(&v)) return *b ? 1 : 0;
    if (auto i = std::get_if<long long>(&v)) return *i;
    if (auto d = std::get_if<double>(&v)) {
        // A whole number in range (QVariant's rule for a double read as int).
        constexpr double kLo = -9223372036854775808.0;
        constexpr double kHi = 9223372036854775808.0;
        if (std::trunc(*d) == *d && *d >= kLo && *d < kHi)
            return static_cast<long long>(*d);
        return std::nullopt;
    }
    if (auto s = std::get_if<std::string>(&v)) return parseInt(*s);
    return std::nullopt;
}

std::optional<double> SettingsStore::toDouble(const SettingValue &v)
{
    if (auto b = std::get_if<bool>(&v)) return *b ? 1.0 : 0.0;
    if (auto i = std::get_if<long long>(&v)) return static_cast<double>(*i);
    if (auto d = std::get_if<double>(&v)) return *d;
    if (auto s = std::get_if<std::string>(&v)) return parseDouble(*s);
    return std::nullopt;
}

std::optional<std::string> SettingsStore::toString(const SettingValue &v)
{
    if (auto b = std::get_if<bool>(&v)) return std::string(*b ? "true" : "false");
    if (auto i = std::get_if<long long>(&v)) return std::to_string(*i);
    if (auto d = std::get_if<double>(&v)) {
        char buf[64];
        const auto r = std::to_chars(buf, buf + sizeof buf, *d);   // shortest round trip
        return std::string(buf, r.ptr);
    }
    if (auto s = std::get_if<std::string>(&v)) return *s;
    return std::nullopt;   // lists and bytes are not text
}

std::optional<StringList> SettingsStore::toStringList(const SettingValue &v)
{
    if (auto l = std::get_if<StringList>(&v)) return *l;
    if (auto s = std::get_if<std::string>(&v)) return StringList{*s};
    return std::nullopt;
}

std::optional<Bytes> SettingsStore::toBytes(const SettingValue &v)
{
    if (auto y = std::get_if<Bytes>(&v)) return *y;
    if (auto s = std::get_if<std::string>(&v)) return Bytes(s->begin(), s->end());
    return std::nullopt;
}

std::optional<bool> SettingsStore::getBool(std::string_view k) const
{
    const auto v = read(k);
    return v ? toBool(*v) : std::nullopt;
}
std::optional<long long> SettingsStore::getInt(std::string_view k) const
{
    const auto v = read(k);
    return v ? toInt(*v) : std::nullopt;
}
std::optional<double> SettingsStore::getDouble(std::string_view k) const
{
    const auto v = read(k);
    return v ? toDouble(*v) : std::nullopt;
}
std::optional<std::string> SettingsStore::getString(std::string_view k) const
{
    const auto v = read(k);
    return v ? toString(*v) : std::nullopt;
}
std::optional<StringList> SettingsStore::getStringList(std::string_view k) const
{
    const auto v = read(k);
    return v ? toStringList(*v) : std::nullopt;
}
std::optional<Bytes> SettingsStore::getBytes(std::string_view k) const
{
    const auto v = read(k);
    return v ? toBytes(*v) : std::nullopt;
}

// ---- MemoryStore -----------------------------------------------------------

std::optional<SettingValue> MemoryStore::read(std::string_view key) const
{
    const auto it = values_.find(key);
    if (it == values_.end())
        return std::nullopt;
    return it->second;
}

void MemoryStore::write(std::string_view key, const SettingValue &value)
{
    values_.insert_or_assign(std::string(key), value);
}

void MemoryStore::remove(std::string_view key)
{
    const std::string k(key);
    const std::string sub = k + '/';
    for (auto it = values_.begin(); it != values_.end();) {
        if (it->first == k || it->first.compare(0, sub.size(), sub) == 0)
            it = values_.erase(it);
        else
            ++it;
    }
}

bool MemoryStore::contains(std::string_view key) const
{
    return values_.find(key) != values_.end();
}

std::vector<std::string> MemoryStore::childKeys(std::string_view group) const
{
    const std::string p = prefixOf(group);
    std::vector<std::string> out;
    for (const auto &[k, v] : values_) {
        if (k.compare(0, p.size(), p) != 0)
            continue;
        const std::string rest = k.substr(p.size());
        if (!rest.empty() && rest.find('/') == std::string::npos)
            out.push_back(rest);
    }
    return out;   // map order: sorted
}

std::vector<std::string> MemoryStore::childGroups(std::string_view group) const
{
    const std::string p = prefixOf(group);
    std::set<std::string> out;
    for (const auto &[k, v] : values_) {
        if (k.compare(0, p.size(), p) != 0)
            continue;
        const std::string rest = k.substr(p.size());
        const auto slash = rest.find('/');
        if (slash != std::string::npos && slash > 0)
            out.insert(rest.substr(0, slash));
    }
    return {out.begin(), out.end()};
}

std::vector<std::string> MemoryStore::allKeys() const
{
    std::vector<std::string> out;
    out.reserve(values_.size());
    for (const auto &[k, v] : values_)
        out.push_back(k);
    return out;
}

} // namespace lyra::core
