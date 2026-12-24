// Lyra — the settings catalog: rows, pattern helpers (ticket 04).
// See core/Setting.h.
#include "core/Setting.h"
#include "core/QSettingsStore.h"

#include <regex>

namespace lyra::core {

Catalog &Catalog::global()
{
    static Catalog c;
    return c;
}

Catalog::Catalog() = default;
Catalog::Catalog(SettingsStore &store) : store_(&store) {}
Catalog::~Catalog() = default;

SettingsStore &Catalog::store()
{
    if (!store_) {
        // The app's own settings (organisation / application names set at
        // startup), created on first use.
        owned_ = std::make_unique<QSettingsStore>();
        store_ = owned_.get();
    }
    return *store_;
}

void Catalog::setStore(SettingsStore &store)
{
    store_ = &store;
    owned_.reset();
}

void Catalog::add(SettingInfo info)
{
    if (find(info.key)) {
        if (std::find(duplicates_.begin(), duplicates_.end(), info.key) == duplicates_.end())
            duplicates_.push_back(info.key);
        return;
    }
    rows_.push_back(std::move(info));
}

const SettingInfo *Catalog::find(std::string_view keyOrPattern) const
{
    for (const SettingInfo &r : rows_)
        if (r.key == keyOrPattern)
            return &r;
    return nullptr;
}

namespace {

// Pattern pieces: literal text and placeholder names, alternating.
struct Piece {
    bool placeholder;
    std::string text;
};

std::vector<Piece> splitPattern(std::string_view p)
{
    std::vector<Piece> out;
    std::string lit;
    for (std::size_t i = 0; i < p.size();) {
        if (p[i] == '{') {
            const auto close = p.find('}', i);
            if (close == std::string_view::npos)
                throw std::invalid_argument("settings pattern `" + std::string(p) + "`: unclosed {");
            if (!lit.empty()) { out.push_back({false, lit}); lit.clear(); }
            out.push_back({true, std::string(p.substr(i + 1, close - i - 1))});
            i = close + 1;
        } else {
            lit += p[i++];
        }
    }
    if (!lit.empty())
        out.push_back({false, lit});
    return out;
}

std::string regexEscape(const std::string &s)
{
    static const std::string meta = R"(\^$.|?*+()[]{})";
    std::string out;
    for (char c : s) {
        if (meta.find(c) != std::string::npos)
            out += '\\';
        out += c;
    }
    return out;
}

} // namespace

bool SettingInfo::matches(std::string_view storedKey, StringList *parts) const
{
    if (!isPattern())
        return storedKey == key;
    std::string re;
    for (const Piece &pc : splitPattern(key))
        re += pc.placeholder ? std::string("([^/]+)") : regexEscape(pc.text);
    std::smatch m;
    const std::string k(storedKey);
    if (!std::regex_match(k, m, std::regex(re)))
        return false;
    if (parts) {
        parts->clear();
        for (std::size_t i = 1; i < m.size(); ++i)
            parts->push_back(m[i].str());
    }
    return true;
}

namespace detail {

StringList patternPlaceholders(std::string_view pattern)
{
    StringList names;
    for (const Piece &pc : splitPattern(pattern))
        if (pc.placeholder)
            names.push_back(pc.text);
    return names;
}

std::string fillPattern(std::string_view pattern, const StringList &parts)
{
    std::string out;
    std::size_t i = 0;
    for (const Piece &pc : splitPattern(pattern))
        out += pc.placeholder ? parts.at(i++) : pc.text;
    return out;
}

std::string checkedKeyPart(std::string part)
{
    if (part.empty() || part.find('/') != std::string::npos)
        throw std::invalid_argument("settings key part `" + part + "`: empty or has '/'");
    return part;
}

} // namespace detail

} // namespace lyra::core
