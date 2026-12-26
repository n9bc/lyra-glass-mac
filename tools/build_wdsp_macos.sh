#!/usr/bin/env bash
#
# Lyra — build the WDSP DSP engine as a native macOS dylib.
#
# WDSP (TAPR OpenHPSDR-wdsp, Dr. Warren Pratt NR0V, GPL v3+) ships as
# Windows binaries in _native/.  This script builds the same library from
# upstream source for macOS, using the POSIX shim in
# third_party/wdsp_posix/include (see that directory for the mapping).
#
# The WDSP source is fetched, not vendored: it is a large GPL tree with its
# own upstream, and Lyra links it at runtime rather than compiling it in.
#
# Usage:
#   tools/build_wdsp_macos.sh [output-dir]
#
# The build is pinned: the checkout must be exactly WDSP_COMMIT, with no local
# changes under "${WDSP_TAG}/Source", and its version.c must report
# WDSP_EXPECT_VERSION.  The script never resets or deletes the checkout.  Only that commit carries a
# complete "wdsp 2.11" tree (81 translation units, 542 exports).
#
# One file is changed, in a copy: channel.c, by third_party/wdsp_posix/channel-close.patch,
# which says why.
#
# Environment:
#   WDSP_ARCH            arm64 (default) | x86_64 | "arm64 x86_64" for a universal build
#   WDSP_TAG             upstream WDSP version directory (default "wdsp 2.11")
#   WDSP_COMMIT          upstream commit to build (default: the pin, e69de50...)
#   WDSP_UPSTREAM        URL or path of a clone to fetch WDSP_COMMIT from
#                        (default: the TAPR GitHub repository)
#   WDSP_EXPECT_VERSION  value version.c must declare (default 211)
#
set -euo pipefail

readonly REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly SHIM_DIR="${REPO_ROOT}/third_party/wdsp_posix/include"
readonly CLOSE_PATCH="${REPO_ROOT}/third_party/wdsp_posix/channel-close.patch"
readonly WORK_DIR="${REPO_ROOT}/build/wdsp-macos"
readonly SRC_DIR="${WORK_DIR}/OpenHPSDR-wdsp"

OUTPUT_DIR="${1:-${REPO_ROOT}/build/_native}"
WDSP_ARCH="${WDSP_ARCH:-arm64}"
WDSP_TAG="${WDSP_TAG:-wdsp 2.11}"
WDSP_COMMIT="${WDSP_COMMIT:-e69de50d1d702216098019013899ad87534c64e0}"
WDSP_UPSTREAM="${WDSP_UPSTREAM:-https://github.com/TAPR/OpenHPSDR-wdsp.git}"
WDSP_EXPECT_VERSION="${WDSP_EXPECT_VERSION:-211}"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
info() { printf '==> %s\n' "$*"; }

# ---------------------------------------------------------------- checks
[[ "$(uname -s)" == "Darwin" ]] || die "this script targets macOS; see CROSS_PLATFORM.md for Linux"
command -v clang >/dev/null || die "clang not found — install Xcode command line tools"
command -v git   >/dev/null || die "git not found"

# The checkout lives inside the Lyra repository, so git must never act on an
# inherited repository.  git's own list names every variable that redirects a
# repository (git 2.55 prints 15, incl. GIT_COMMON_DIR, GIT_SHALLOW_FILE,
# GIT_CONFIG_PARAMETERS, GIT_CONFIG_COUNT); GIT_CEILING_DIRECTORIES is not in it.
# No git command runs before this line.
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars) GIT_CEILING_DIRECTORIES

[[ -d "${SHIM_DIR}" ]]      || die "POSIX shim missing at ${SHIM_DIR}"
[[ -f "${CLOSE_PATCH}" ]]   || die "patch missing at ${CLOSE_PATCH}"

# FFTW is WDSP's only external dependency.
FFTW_PREFIX="$(brew --prefix fftw 2>/dev/null || true)"
[[ -n "${FFTW_PREFIX}" && -d "${FFTW_PREFIX}" ]] \
    || die "FFTW not found — run: brew install fftw"

# ----------------------------------------------------------- fetch source
mkdir -p "${WORK_DIR}"
if [[ ! -d "${SRC_DIR}/.git" ]]; then
    info "creating WDSP checkout at ${SRC_DIR}"
    git init --quiet "${SRC_DIR}"
fi

# An empty or corrupt .git would make git fall back to the enclosing Lyra
# repository.  Refuse before any fetch or checkout can touch it.
src_physical="$(cd "${SRC_DIR}" && pwd -P)"
toplevel="$(git -C "${SRC_DIR}" rev-parse --show-toplevel 2>/dev/null || true)"
[[ "${toplevel}" == "${src_physical}" ]] \
    || die "${SRC_DIR} is not its own git repository (git reports '${toplevel}', expected '${src_physical}'); remove or repair that checkout directory"

# Fetch from the URL/path itself, not a remote name: an existing checkout's
# "origin" may be a shallow clone of some other revision.  Never re-clone
# over an existing checkout.
current="$(git -C "${SRC_DIR}" rev-parse HEAD 2>/dev/null || true)"
if [[ "${current}" != "${WDSP_COMMIT}" ]]; then
    info "fetching WDSP ${WDSP_COMMIT} from ${WDSP_UPSTREAM}"
    git -C "${SRC_DIR}" fetch --quiet --depth=1 "${WDSP_UPSTREAM}" "${WDSP_COMMIT}" \
        || git -C "${SRC_DIR}" fetch --quiet "${WDSP_UPSTREAM}" "${WDSP_COMMIT}" \
        || die "could not fetch ${WDSP_COMMIT} from ${WDSP_UPSTREAM}"
    git -C "${SRC_DIR}" checkout --quiet --detach FETCH_HEAD
else
    info "reusing WDSP source at ${SRC_DIR}"
fi
[[ "$(git -C "${SRC_DIR}" rev-parse HEAD)" == "${WDSP_COMMIT}" ]] \
    || die "checkout at ${SRC_DIR} is not ${WDSP_COMMIT}"
[[ -z "$(git -C "${SRC_DIR}" status --porcelain --untracked-files=all -- "${WDSP_TAG}/Source")" ]] \
    || die "the pinned tree has local changes under ${SRC_DIR}/${WDSP_TAG}/Source; inspect with: git -C '${SRC_DIR}' status (this script does not reset it)"

readonly WDSP_SRC="${SRC_DIR}/${WDSP_TAG}/Source"
[[ -d "${WDSP_SRC}" ]] || die "WDSP source not found at ${WDSP_SRC} (check WDSP_TAG)"
grep -qF "const int version = ${WDSP_EXPECT_VERSION};" "${WDSP_SRC}/version.c" \
    || die "${WDSP_SRC}/version.c does not declare version ${WDSP_EXPECT_VERSION}"

# ---------------------------------------------------------------- compile
OBJ_DIR="${WORK_DIR}/obj"
rm -rf "${OBJ_DIR}"
mkdir -p "${OBJ_DIR}" "${OUTPUT_DIR}"

# The checkout stays as it is: the patch goes on a copy.  patch calls it a success when a
# hunk fits only some lines away, and says so only with --verbose; here that is a failure.
readonly CHANNEL_C="${OBJ_DIR}/channel.c"
info "patching a copy of channel.c"
cp "${WDSP_SRC}/channel.c" "${CHANNEL_C}"
patch_log="$(/usr/bin/patch --verbose -f -N -F 0 "${CHANNEL_C}" "${CLOSE_PATCH}" 2>&1)" \
    || die "${CLOSE_PATCH} does not apply: ${patch_log}"
[[ ! "${patch_log}" =~ \(offset|fuzz ]] \
    || die "${CLOSE_PATCH} was made for another channel.c: ${patch_log}"

arch_flags=()
for arch in ${WDSP_ARCH}; do
    arch_flags+=(-arch "${arch}")
done

# -fvisibility=hidden plus the __declspec(dllexport) remap means exactly
# the symbols WDSP marks PORT are exported — the same contract as the
# Windows DLL, so Lyra's loader resolves an identical symbol set.
compile_flags=(
    "${arch_flags[@]}"
    -O2 -std=gnu11 -fPIC
    -fvisibility=hidden
    # Pins clang's default so static builds of the same sources match.
    -ffp-contract=on
    -D'__declspec(a)=__attribute__((visibility("default")))'
    -I"${SHIM_DIR}"
    -I"${WDSP_SRC}"
    -I"${FFTW_PREFIX}/include"
    # WDSP is long-lived C written for MSVC's permissive front end; clang
    # 21 promotes several of these legacy constructs to errors by default.
    # They are pre-existing upstream style, not portability defects.
    -Wno-implicit-int
    -Wno-implicit-function-declaration
    -Wno-deprecated-non-prototype
    -Wno-incompatible-pointer-types
    -Wno-int-conversion
    -Wno-parentheses
    -Wno-unused-value
    -Wno-ignored-attributes
)

sources=("${WDSP_SRC}"/*.c)
[[ ${#sources[@]} -gt 0 ]] || die "no .c files found in ${WDSP_SRC}"

info "compiling ${#sources[@]} translation units for [${WDSP_ARCH}]"
compiled=0
for source in "${sources[@]}"; do
    object="${OBJ_DIR}/$(basename "${source}" .c).o"
    if [[ "${source}" == "${WDSP_SRC}/channel.c" ]]; then source="${CHANNEL_C}"; fi
    clang -c "${compile_flags[@]}" -o "${object}" "${source}"
    compiled=$((compiled + 1))
done
info "compiled ${compiled} objects"

# ------------------------------------------------------------------ link
readonly DYLIB="${OUTPUT_DIR}/libwdsp.dylib"
info "linking ${DYLIB}"
clang -dynamiclib "${arch_flags[@]}" \
    -o "${DYLIB}" \
    "${OBJ_DIR}"/*.o \
    -L"${FFTW_PREFIX}/lib" -lfftw3 -lfftw3f -lm -lpthread \
    -install_name "@rpath/libwdsp.dylib"

# --------------------------------------------------------------- verify
# Read the exported text symbols ONCE.  (Piping nm into `grep -q` per
# symbol would let grep close the pipe early, killing nm with SIGPIPE and
# tripping `set -o pipefail` — a false "missing symbol" report.)
exports="$(nm -gU "${DYLIB}" | awk '$2 == "T" { print substr($3, 2) }' | sort -u)"
info "exported symbols: $(printf '%s\n' "${exports}" | wc -l | tr -d ' ')"

# The entry points Lyra treats as fatal if unresolved (wdsp_native.cpp), plus
# the pinned version's GetWDSPVersion and NNR entry points (soft-resolved by
# Lyra, but this pin must export them).
missing=0
for symbol in OpenChannel CloseChannel SetChannelState fexchange0 \
              SetRXAMode RXASetPassband SetRXAAGCMode XCreateAnalyzer \
              GetPixels SetAnalyzer Spectrum0 SetTXAMode create_resample \
              GetWDSPVersion SetRXANNRRun SetRXANNRMaskFloor SetRXANNRModel; do
    if ! printf '%s\n' "${exports}" | grep -qx "${symbol}"; then
        printf 'MISSING required export: %s\n' "${symbol}" >&2
        missing=$((missing + 1))
    fi
done
[[ ${missing} -eq 0 ]] || die "${missing} required WDSP export(s) missing"

info "OK — $(file -b "${DYLIB}")"
info "wrote ${DYLIB}"
