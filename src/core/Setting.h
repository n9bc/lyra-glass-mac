// Lyra — the typed settings catalog (ticket 04, qt-free-engine).
//
// Every setting is a row declared once, next to the code that owns it:
//
//   inline lyra::core::Setting<int> kTuneDrive{
//       "tx/tune_drive_pct", 25, lyra::core::Range<int>{0, 100}};
//   kTuneDrive.get();  kTuneDrive.set(59);  kTuneDrive.changed.connect(...);
//
// A row holds its key, type, default, optional range (clamped on read and on
// write) and flags.  A key built at run time (per rig, band, slot ...) is a
// pattern row with typed placeholders:
//
//   inline lyra::core::SettingPattern<int, int> kGenFreq{
//       "gen/{slot}/freq", [](int slot) { ... per-slot default ... }};
//   kGenFreq.at(2).set(7074000);
//
// Rows register in a Catalog, which lists them all (key or pattern, type,
// default, range, flags): what the console's settings panes, MCP and backup
// read instead of keeping key lists and defaults of their own.  The catalog
// reads and writes through a SettingsStore (core/SettingsStore.h).
//
// changed fires after a write through the catalog changes the value read
// back (set, reset).  A write that leaves the value as it was is silent.
// Main thread only.
#pragma once

#include "core/Signal.h"
#include "core/SettingsStore.h"

#include <algorithm>
#include <cstddef>
#include <deque>
#include <functional>
#include <limits>
#include <memory>
#include <optional>
#include <stdexcept>
#include <string>
#include <string_view>
#include <type_traits>
#include <utility>
#include <vector>

namespace lyra::core {

// Index order matches SettingValue.
enum class SettingType { Bool, Int, Double, String, StringList, Bytes };

struct SettingFlag {
    enum : unsigned {
        None = 0,
        // Not restored at launch: starts at its default every session
        // (as CONTEXT.md defines it for the MCP switches).
        NeverRestored = 1u << 0,
    };
};

template <class T>
struct Range {
    T lo;
    T hi;
};

// One catalog row, as tools see it.
struct SettingInfo {
    std::string key;                       // the key, or the pattern
    SettingType type = SettingType::Int;
    std::optional<SettingValue> defaultValue;   // empty when it varies per instance
    std::optional<double> lo, hi;               // numeric rows with a range
    unsigned flags = SettingFlag::None;
    StringList placeholders;               // pattern rows: names in order

    bool isPattern() const { return !placeholders.empty(); }
    // Whether a stored key is this row (or an instance of this pattern);
    // `parts` receives the placeholder values.
    bool matches(std::string_view storedKey, StringList *parts = nullptr) const;
};

class Catalog {
public:
    // The app's catalog; its store is the app's settings (QSettingsStore)
    // unless setStore() installed another.
    static Catalog &global();

    Catalog();                                   // store chosen lazily
    explicit Catalog(SettingsStore &store);
    Catalog(const Catalog &) = delete;
    Catalog &operator=(const Catalog &) = delete;
    ~Catalog();

    SettingsStore &store();
    void setStore(SettingsStore &store);

    void add(SettingInfo info);
    const std::deque<SettingInfo> &rows() const { return rows_; }
    const SettingInfo *find(std::string_view keyOrPattern) const;
    // Keys or patterns declared by more than one row.
    StringList duplicates() const { return duplicates_; }

private:
    SettingsStore *store_ = nullptr;
    std::unique_ptr<SettingsStore> owned_;
    std::deque<SettingInfo> rows_;
    StringList duplicates_;
};

namespace detail {

template <class T> struct SettingTraits;

template <> struct SettingTraits<bool> {
    static constexpr SettingType type = SettingType::Bool;
    static SettingValue toValue(bool v) { return v; }
    static std::optional<bool> read(const SettingsStore &s, std::string_view k) { return s.getBool(k); }
};
template <> struct SettingTraits<int> {
    static constexpr SettingType type = SettingType::Int;
    static SettingValue toValue(int v) { return static_cast<long long>(v); }
    static std::optional<int> read(const SettingsStore &s, std::string_view k)
    {
        const auto v = s.getInt(k);
        if (!v || *v < std::numeric_limits<int>::min() || *v > std::numeric_limits<int>::max())
            return std::nullopt;
        return static_cast<int>(*v);
    }
};
template <> struct SettingTraits<long long> {
    static constexpr SettingType type = SettingType::Int;
    static SettingValue toValue(long long v) { return v; }
    static std::optional<long long> read(const SettingsStore &s, std::string_view k) { return s.getInt(k); }
};
template <> struct SettingTraits<double> {
    static constexpr SettingType type = SettingType::Double;
    static SettingValue toValue(double v) { return v; }
    static std::optional<double> read(const SettingsStore &s, std::string_view k) { return s.getDouble(k); }
};
template <> struct SettingTraits<std::string> {
    static constexpr SettingType type = SettingType::String;
    static SettingValue toValue(const std::string &v) { return v; }
    static std::optional<std::string> read(const SettingsStore &s, std::string_view k) { return s.getString(k); }
};
template <> struct SettingTraits<StringList> {
    static constexpr SettingType type = SettingType::StringList;
    static SettingValue toValue(const StringList &v) { return v; }
    static std::optional<StringList> read(const SettingsStore &s, std::string_view k) { return s.getStringList(k); }
};
template <> struct SettingTraits<Bytes> {
    static constexpr SettingType type = SettingType::Bytes;
    static SettingValue toValue(const Bytes &v) { return v; }
    static std::optional<Bytes> read(const SettingsStore &s, std::string_view k) { return s.getBytes(k); }
};

template <class T>
T clampTo(const T &v, const std::optional<Range<T>> &r)
{
    if constexpr (std::is_arithmetic_v<T> && !std::is_same_v<T, bool>) {
        if (r)
            return std::clamp(v, r->lo, r->hi);
    }
    return v;
}

template <class T>
SettingInfo makeInfo(std::string key, std::optional<SettingValue> def,
                     const std::optional<Range<T>> &range, unsigned flags,
                     StringList placeholders)
{
    SettingInfo info;
    info.key = std::move(key);
    info.type = SettingTraits<T>::type;
    info.defaultValue = std::move(def);
    if constexpr (std::is_arithmetic_v<T> && !std::is_same_v<T, bool>) {
        if (range) {
            info.lo = static_cast<double>(range->lo);
            info.hi = static_cast<double>(range->hi);
        }
    }
    info.flags = flags;
    info.placeholders = std::move(placeholders);
    return info;
}

// The placeholder names of a pattern, in order ("a/{x}/b_{y}" -> x, y).
StringList patternPlaceholders(std::string_view pattern);
// Substitute `parts` into a pattern, in order.
std::string fillPattern(std::string_view pattern, const StringList &parts);

// One value written into a key: never empty, never a '/'.
std::string checkedKeyPart(std::string part);

// The text of a placeholder value.  Overload settingKeyPart() next to a
// strong type (found by argument-dependent lookup) to use it as one.
inline std::string settingKeyPart(const std::string &s) { return s; }
inline std::string settingKeyPart(std::string_view s) { return std::string(s); }
inline std::string settingKeyPart(const char *s) { return std::string(s); }
template <class I, std::enable_if_t<std::is_integral_v<I> && !std::is_same_v<I, bool>, int> = 0>
std::string settingKeyPart(I n) { return std::to_string(n); }

} // namespace detail

// A setting with a fixed key.
template <class T>
class Setting {
    using Traits = detail::SettingTraits<T>;

public:
    Setting(Catalog &catalog, std::string key, T def,
            std::optional<Range<T>> range = std::nullopt, unsigned flags = SettingFlag::None)
        : catalog_(catalog), key_(std::move(key)), def_(std::move(def)), range_(range)
    {
        catalog_.add(detail::makeInfo<T>(key_, Traits::toValue(def_), range_, flags, {}));
    }
    Setting(std::string key, T def,
            std::optional<Range<T>> range = std::nullopt, unsigned flags = SettingFlag::None)
        : Setting(Catalog::global(), std::move(key), std::move(def), range, flags) {}

    Setting(const Setting &) = delete;
    Setting &operator=(const Setting &) = delete;

    const std::string &key() const { return key_; }
    const T &defaultValue() const { return def_; }

    // The stored value, clamped; the default when unset or undecodable.
    T get() const
    {
        const auto v = Traits::read(catalog_.store(), key_);
        return v ? detail::clampTo(*v, range_) : def_;
    }
    bool isSet() const { return catalog_.store().contains(key_); }

    void set(const T &v)
    {
        const T before = get();
        catalog_.store().write(key_, Traits::toValue(detail::clampTo(v, range_)));
        if (!(get() == before))
            changed.fire();
    }
    // Back to the default: the key is removed.
    void reset()
    {
        const T before = get();
        catalog_.store().remove(key_);
        if (!(get() == before))
            changed.fire();
    }

    Signal<> changed;

private:
    Catalog &catalog_;
    std::string key_;
    T def_;
    std::optional<Range<T>> range_;
};

// A setting whose key has placeholders, e.g. "gen/{slot}/freq" or
// "rig/{rig}/band_mem/{band}/tuneDrive".  Ph... are the placeholder types,
// in order; each is turned into key text by settingKeyPart().
template <class T, class... Ph>
class SettingPattern {
    using Traits = detail::SettingTraits<T>;

public:
    using DefaultFn = std::function<T(const Ph &...)>;

    // One default for every instance.
    SettingPattern(Catalog &catalog, std::string pattern, T def,
                   std::optional<Range<T>> range = std::nullopt, unsigned flags = SettingFlag::None)
        : SettingPattern(catalog, std::move(pattern), DefaultFn(), std::optional<T>(std::move(def)), range, flags) {}
    // A default that depends on the placeholders.
    SettingPattern(Catalog &catalog, std::string pattern, DefaultFn defFn,
                   std::optional<Range<T>> range = std::nullopt, unsigned flags = SettingFlag::None)
        : SettingPattern(catalog, std::move(pattern), std::move(defFn), std::nullopt, range, flags) {}
    SettingPattern(std::string pattern, T def,
                   std::optional<Range<T>> range = std::nullopt, unsigned flags = SettingFlag::None)
        : SettingPattern(Catalog::global(), std::move(pattern), std::move(def), range, flags) {}
    SettingPattern(std::string pattern, DefaultFn defFn,
                   std::optional<Range<T>> range = std::nullopt, unsigned flags = SettingFlag::None)
        : SettingPattern(Catalog::global(), std::move(pattern), std::move(defFn), range, flags) {}

    SettingPattern(const SettingPattern &) = delete;
    SettingPattern &operator=(const SettingPattern &) = delete;

    const std::string &pattern() const { return pattern_; }

    // One instance of the pattern.
    class Ref {
    public:
        const std::string &key() const { return key_; }
        const T &defaultValue() const { return def_; }
        T get() const
        {
            const auto v = Traits::read(p_->catalog_.store(), key_);
            return v ? detail::clampTo(*v, p_->range_) : def_;
        }
        bool isSet() const { return p_->catalog_.store().contains(key_); }
        void set(const T &v) const
        {
            const T before = get();
            p_->catalog_.store().write(key_, Traits::toValue(detail::clampTo(v, p_->range_)));
            if (!(get() == before))
                p_->changed.fire(key_);
        }
        void reset() const
        {
            const T before = get();
            p_->catalog_.store().remove(key_);
            if (!(get() == before))
                p_->changed.fire(key_);
        }

    private:
        friend class SettingPattern;
        Ref(const SettingPattern *p, std::string key, T def)
            : p_(p), key_(std::move(key)), def_(std::move(def)) {}
        const SettingPattern *p_;
        std::string key_;
        T def_;
    };

    // Throws std::invalid_argument for an empty value or one with '/'.
    Ref at(const Ph &...ph) const
    {
        using detail::settingKeyPart;
        StringList parts{detail::checkedKeyPart(settingKeyPart(ph))...};
        T def = def_ ? *def_ : defFn_(ph...);
        return Ref(this, detail::fillPattern(pattern_, parts), std::move(def));
    }

    // Fires with the concrete key after a write changes an instance.
    mutable Signal<const std::string &> changed;

private:
    SettingPattern(Catalog &catalog, std::string pattern, DefaultFn defFn,
                   std::optional<T> def, std::optional<Range<T>> range, unsigned flags)
        : catalog_(catalog), pattern_(std::move(pattern)), defFn_(std::move(defFn)),
          def_(std::move(def)), range_(range)
    {
        StringList names = detail::patternPlaceholders(pattern_);
        if (names.size() != sizeof...(Ph) || names.empty())
            throw std::invalid_argument("settings pattern `" + pattern_ + "` has "
                                        + std::to_string(names.size()) + " placeholders, its type has "
                                        + std::to_string(sizeof...(Ph)));
        if (!def_ && !defFn_)
            throw std::invalid_argument("settings pattern `" + pattern_ + "` has no default");
        std::optional<SettingValue> shown;
        if (def_)
            shown = Traits::toValue(*def_);
        catalog_.add(detail::makeInfo<T>(pattern_, std::move(shown), range_, flags, std::move(names)));
    }

    Catalog &catalog_;
    std::string pattern_;
    DefaultFn defFn_;
    std::optional<T> def_;
    std::optional<Range<T>> range_;
};

} // namespace lyra::core
