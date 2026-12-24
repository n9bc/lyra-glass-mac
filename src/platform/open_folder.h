// Lyra — show a folder in Finder.
//
// Replaced QDesktopServices::openUrl(QUrl::fromLocalFile(dir)) on
// 2026-12-06 so the engine no longer needs Qt Gui.  `path` is an absolute
// UTF-8 path; a folder that doesn't exist is ignored.  Call from the GUI
// thread.

#pragma once

#include <string>

namespace lyra::platform {

void openFolder(const std::string &path);

}  // namespace lyra::platform
