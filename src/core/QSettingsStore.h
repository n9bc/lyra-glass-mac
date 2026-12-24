// Lyra — lyra::core::QSettingsStore: the settings store on QSettings, the
// app's plist in ~/Library/Preferences (ticket 04).  See core/SettingsStore.h.
#pragma once

#include "core/SettingsStore.h"

#include <memory>
#include <string>

namespace lyra::core {

class QSettingsStore : public SettingsStore {
public:
    // The app's own settings (its organisation and application names).
    QSettingsStore();
    // A named domain: tests use a throwaway one.
    QSettingsStore(const std::string &organization, const std::string &application);
    // A plist file read and written directly (e.g. an exported copy).
    static std::unique_ptr<QSettingsStore> fromPlistFile(const std::string &path);
    ~QSettingsStore() override;

    std::optional<SettingValue> read(std::string_view key) const override;
    void write(std::string_view key, const SettingValue &value) override;
    void remove(std::string_view key) override;
    bool contains(std::string_view key) const override;
    std::vector<std::string> childKeys(std::string_view group) const override;
    std::vector<std::string> childGroups(std::string_view group) const override;
    std::vector<std::string> allKeys() const override;

    // Flush to disk now (QSettings otherwise syncs on its own schedule).
    void sync();
    // The backing file, and test cleanup for a throwaway domain.
    std::string fileName() const;
    void clearAll();
    void removeBackingFile();

private:
    struct Impl;
    explicit QSettingsStore(std::unique_ptr<Impl> d);
    std::unique_ptr<Impl> d_;
};

} // namespace lyra::core
