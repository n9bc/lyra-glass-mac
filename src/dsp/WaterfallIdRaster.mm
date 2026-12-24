// Lyra — #175 TX Waterfall callsign ID: the text raster, drawn with Core Text.
// See WaterfallId.h.  Replaced the QPainter/QImage raster on 2026-12-06 so the
// engine no longer needs Qt Gui; the look is kept: bold Arial Narrow at 75 %
// width, 6 px
// letter gap, capitals filling the row height, antialiasing off.

#include "dsp/WaterfallId.h"

#include <algorithm>
#include <string>

#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <CoreText/CoreText.h>

namespace lyra::dsp {

namespace {

// Holds a Core Foundation object and releases it on scope exit.
template <typename T>
struct CfRef {
    T ref = nullptr;
    explicit CfRef(T r) : ref(r) {}
    ~CfRef() { if (ref) CFRelease(ref); }
    CfRef(const CfRef &) = delete;
    CfRef &operator=(const CfRef &) = delete;
    explicit operator bool() const { return ref != nullptr; }
};

std::string_view trimmed(std::string_view s)
{
    const auto isSpace = [](char c) {
        return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f' || c == '\v';
    };
    while (!s.empty() && isSpace(s.front())) s.remove_prefix(1);
    while (!s.empty() && isSpace(s.back()))  s.remove_suffix(1);
    return s;
}

// The Qt raster asked for bold Arial at Condensed stretch (75 %), which Qt
// drew as Arial Narrow Bold squeezed to 75 % wide.  Same here, with Arial
// Bold, then the system bold face, if Arial Narrow is missing.
CTFontRef makeFont(CGFloat px)
{
    const CGAffineTransform condensed = CGAffineTransformMakeScale(0.75, 1.0);
    for (const char *name : {"ArialNarrow-Bold", "Arial-BoldMT"}) {
        CfRef<CFStringRef> n(CFStringCreateWithCString(nullptr, name,
                                                       kCFStringEncodingUTF8));
        CTFontRef f = CTFontCreateWithName(n.ref, px, &condensed);
        if (!f)
            continue;
        CfRef<CFStringRef> got(CTFontCopyPostScriptName(f));
        if (got && CFStringCompare(got.ref, n.ref, 0) == kCFCompareEqualTo)
            return f;   // CTFontCreateWithName substitutes silently; check.
        CFRelease(f);
    }
    CfRef<CTFontRef> sys(CTFontCreateUIFontForLanguage(
        kCTFontUIFontEmphasizedSystem, px, nullptr));
    return sys ? CTFontCreateCopyWithAttributes(sys.ref, px, &condensed, nullptr)
               : nullptr;
}

} // namespace

std::vector<std::uint64_t> WaterfallId::rasterColumns(std::string_view text,
                                                      int rows)
{
    rows = std::clamp(rows, 1, 64);
    std::vector<std::uint64_t> cols;
    const std::string_view s = trimmed(text);
    if (s.empty())
        return cols;

    CfRef<CFStringRef> str(CFStringCreateWithBytes(
        nullptr, reinterpret_cast<const UInt8 *>(s.data()),
        static_cast<CFIndex>(s.size()), kCFStringEncodingUTF8, false));
    if (!str)
        return cols;   // not valid UTF-8

    // Size the glyphs so the CAPITALS fill the row height (caps ≈ 0.7×em →
    // ~1.4× pixel size); at rows=48 this is a ~67 px face = smooth curves.
    CfRef<CTFontRef> font(makeFont(std::max(6, rows * 7 / 5)));
    if (!font)
        return cols;

    const CGFloat letterGap = 6.0;   // operator wanted glyphs further apart
    CfRef<CGColorSpaceRef> gray(CGColorSpaceCreateDeviceGray());
    const CGFloat white[] = {1.0, 1.0};
    CfRef<CGColorRef> ink(CGColorCreate(gray.ref, white));
    const void *keys[] = {kCTFontAttributeName, kCTKernAttributeName,
                          kCTForegroundColorAttributeName};
    CfRef<CFNumberRef> kern(CFNumberCreate(nullptr, kCFNumberCGFloatType,
                                           &letterGap));
    const void *vals[] = {font.ref, kern.ref, ink.ref};
    CfRef<CFDictionaryRef> attrs(CFDictionaryCreate(
        nullptr, keys, vals, 3, &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks));
    CfRef<CFAttributedStringRef> astr(
        CFAttributedStringCreate(nullptr, str.ref, attrs.ref));
    CfRef<CTLineRef> line(CTLineCreateWithAttributedString(astr.ref));

    const int imgH = rows;
    const double advance = CTLineGetTypographicBounds(line.ref, nullptr,
                                                      nullptr, nullptr);
    const int imgW = std::max(8, static_cast<int>(advance) + 4);   // sized to the text

    // 8-bit gray, black background.  Row 0 in memory is the TOP of the image.
    std::vector<unsigned char> px(static_cast<size_t>(imgW) * imgH, 0);
    CfRef<CGContextRef> ctx(CGBitmapContextCreate(
        px.data(), imgW, imgH, 8, imgW, gray.ref, kCGImageAlphaNone));
    if (!ctx)
        return cols;
    CGContextSetShouldAntialias(ctx.ref, false);
    CGContextSetAllowsAntialiasing(ctx.ref, false);
    CGContextSetShouldSmoothFonts(ctx.ref, false);
    CGContextSetAllowsFontSmoothing(ctx.ref, false);

    // Vertically centre the capitals in the row height so they fill it.
    // Core Graphics counts y from the bottom, so the baseline sits at
    // imgH − baselineFromTop.
    const double capH = CTFontGetCapHeight(font.ref);
    const int cap = capH > 0 ? static_cast<int>(capH) : (imgH * 7 / 10);
    const int baselineFromTop = (imgH + cap) / 2;
    CGContextSetTextPosition(ctx.ref, 2.0, imgH - baselineFromTop);
    CTLineDraw(line.ref, ctx.ref);
    CGContextFlush(ctx.ref);

    // Scan columns left→right; a pixel is "on" above 50 % grey.
    int first = -1, last = -1;
    std::vector<std::uint64_t> raw(static_cast<size_t>(imgW), 0);
    for (int x = 0; x < imgW; ++x) {
        std::uint64_t m = 0;
        for (int y = 0; y < imgH; ++y)
            if (px[static_cast<size_t>(y) * imgW + x] >= 128)
                m |= (1ull << y);   // bit y, row 0 = top
        raw[static_cast<size_t>(x)] = m;
        if (m != 0) {
            if (first < 0)
                first = x;
            last = x;
        }
    }
    if (first < 0)
        return cols;   // nothing drawn

    cols.assign(raw.begin() + first, raw.begin() + last + 1);
    return cols;
}

} // namespace lyra::dsp
