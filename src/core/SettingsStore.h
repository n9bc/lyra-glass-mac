// Lyra — lyra::core::SettingsStore: where settings live (ticket 04,
// qt-free-engine).  An internal backend under the typed catalog
// (core/Setting.h): engine code reads and writes settings through catalog
// rows, not through a store.
//
// Keys are QSettings-style paths, "group/sub/name"; the plist on disk keeps
// them as "group.sub.name".  A stored value is one plist type: bool, integer,
// real, string, string list or raw bytes (SettingValue).  Typed reads apply
// the same conversions for every adapter (the ones QVariant gave the code
// that read with toInt() / toDouble() / toString()), so swapping the adapter
// changes no reading.  Main thread only.
//
// Adapters: QSettingsStore (core/QSettingsStore.h, the app's settings today)
// and MemoryStore (below, for tests).
#pragma once

#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <string_view>
#include <variant>
#include <vector>

namespace lyra::core {

using Bytes = std::vector<std::uint8_t>;
using StringList = std::vector<std::string>;
// Index order is SettingType's.
using SettingValue = std::variant<bool, long long, double, std::string, StringList, Bytes>;

class SettingsStore {
public:
    virtual ~SettingsStore() = default;

    // The stored value as written, or nothing when absent or of a type the
    // store does not model (a dictionary, a list of non-strings, Qt's
    // @Point / @Size layout values).
    virtual std::optional<SettingValue> read(std::string_view key) const = 0;
    virtual void write(std::string_view key, const SettingValue &value) = 0;
    // The key and every key under it.
    virtual void remove(std::string_view key) = 0;
    virtual bool contains(std::string_view key) const = 0;
    // Direct children of `group` ("" = top level), sorted.
    virtual std::vector<std::string> childKeys(std::string_view group) const = 0;
    virtual std::vector<std::string> childGroups(std::string_view group) const = 0;
    // Every key, full path, sorted.
    virtual std::vector<std::string> allKeys() const = 0;

    // Typed reads: nothing when absent or not convertible.
    std::optional<bool> getBool(std::string_view key) const;
    std::optional<long long> getInt(std::string_view key) const;
    std::optional<double> getDouble(std::string_view key) const;
    std::optional<std::string> getString(std::string_view key) const;
    std::optional<StringList> getStringList(std::string_view key) const;
    std::optional<Bytes> getBytes(std::string_view key) const;

    void setBool(std::string_view key, bool v) { write(key, SettingValue(v)); }
    void setInt(std::string_view key, long long v) { write(key, SettingValue(v)); }
    void setDouble(std::string_view key, double v) { write(key, SettingValue(v)); }
    void setString(std::string_view key, std::string v) { write(key, SettingValue(std::move(v))); }
    void setStringList(std::string_view key, StringList v) { write(key, SettingValue(std::move(v))); }
    void setBytes(std::string_view key, Bytes v) { write(key, SettingValue(std::move(v))); }

    // The conversions behind the typed reads, for tools that hold a value.
    static std::optional<bool> toBool(const SettingValue &v);
    static std::optional<long long> toInt(const SettingValue &v);
    static std::optional<double> toDouble(const SettingValue &v);
    static std::optional<std::string> toString(const SettingValue &v);
    static std::optional<StringList> toStringList(const SettingValue &v);
    static std::optional<Bytes> toBytes(const SettingValue &v);
};

// In memory, for tests.  Same semantics as the plist-backed store.
class MemoryStore : public SettingsStore {
public:
    std::optional<SettingValue> read(std::string_view key) const override;
    void write(std::string_view key, const SettingValue &value) override;
    void remove(std::string_view key) override;
    bool contains(std::string_view key) const override;
    std::vector<std::string> childKeys(std::string_view group) const override;
    std::vector<std::string> childGroups(std::string_view group) const override;
    std::vector<std::string> allKeys() const override;

private:
    std::map<std::string, SettingValue, std::less<>> values_;
};

} // namespace lyra::core
