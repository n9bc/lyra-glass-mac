# Composition parity scan.  Run by ctest:
#   cmake -DROOT=<repo> [-DLIST=<list>] -P scratch/composition_parity.cmake
#
# Phase 1 moves MainWindow's services into EngineHost one step at a time.
# docs/architecture/composition_parity.txt lists every class the app's
# composition builds today (KEEP / DROP / UI / ALLOW), the non-class anchor
# statements on the TX path, and instance counts.  A move that drops a
# service, builds a dropped one in the engine, or reorders the start-up fails
# here, so every step has to edit the list on purpose.
#
# Composition set (`//` comments stripped; `/* */` is not modelled):
# - src/main.cpp as the Swift console build (LYRA_OBSERVATORY=ON) compiles
#   it: each `#if !LYRA_OBSERVATORY` ... `#endif` block is cut, and each
#   `#if LYRA_OBSERVATORY` block keeps only its part before `#else`.  These
#   blocks hold the Qt UI build's paths, which go at step 1b.  A block with
#   another `#if` inside, or with no `#endif`, fails G.  No other `#if` is
#   modelled;
# - src/engine/**/*.{h,cpp}, whole;
# - while main.cpp builds `new lyra::ui::MainWindow(`: the bodies of
#   MainWindow::MainWindow and of buildDocks, buildMenus, buildToolbar,
#   restoreLayout and initLayoutUndo in src/mainwindow.cpp (a body runs from
#   its definition line to the first `}` in column 0).  ANCHOR lines search
#   all of mainwindow.cpp under the same condition.
#
# Extraction: `new X(` / `new X{`, `make_unique<X` / `make_shared<X`, and the
# stack form `QApplication app(`.  The last `::` part is kept; `std::` names
# are dropped.
#
# Rules (each error names its letter):
# A. every extracted class is listed;
# B. every KEEP class is extracted at least once;
# C. no DROP or UI class is extracted from src/engine/**;
# D. every ANCHOR and ANCHOR1 text occurs (string(FIND), not a regex);
# E. each COUNT equals the number of extraction matches for that class;
# F. always: main.cpp builds a root (`new lyra::ui::MainWindow(`,
#    `new lyra::engine::EngineHost(`, or both while Phase 1 moves services),
#    every root it builds precedes the startup profile apply, and each of
#    the four TX rack models is built in exactly one root's constructor
#    body.  The apply is `profiles->applyDefaultAtStartup(` in main.cpp, or,
#    since ticket 07 moved it into the engine host, in the body of
#    EngineHost::start; then main.cpp must call `host->start(` after it
#    builds the host (the constructor builds the rack, start() applies).
#    Once src/engine/EngineHost.cpp exists, main.cpp must build
#    `new lyra::engine::EngineHost(`, before MainWindow while that is still
#    built;
# G. the list is missing, holds a non-ASCII byte, `;`, `[` or `]`, an unknown
#    status, a duplicate class or COUNT, a COUNT for an unlisted class or a
#    malformed line, or a body is not found.  The scan stops at G;
# H. each ANCHOR1 text occurs exactly once across the composition files, so a
#    TX hook can be neither lost nor wired twice by a move;
# I. each KEEP class is built in exactly the regions its `owner=` names:
#    `main` (src/main.cpp), `host` (src/engine) and `mw` (the MainWindow
#    bodies), comma-separated.  A move task flips `mw` to `host`.
#
# `//` stripping also cuts a line at a `//` inside a string literal, and a
# string or `/* */` comment can satisfy an anchor.  Today's sources pass with
# both; keep anchors to statements that are code.
#
# List format: one entry per line, whitespace-separated, `#` starts a comment
# (so no entry may contain `#`):
#   KEEP <Class> <step> owner=<main|host|mw,...> <reason...>
#   DROP|UI|ALLOW <Class> <step> <reason...>        (step `-` when none)
#   ANCHOR|ANCHOR1 <text>  (the rest of the line, trimmed, inner spaces kept)
#   COUNT <Class> <n> <reason...>

if(NOT ROOT)
    message(FATAL_ERROR "pass -DROOT=<repo>")
endif()
if(NOT LIST)
    set(LIST "${ROOT}/docs/architecture/composition_parity.txt")
endif()

set(_fail 0)

function(_err rule text)
    message(SEND_ERROR "composition_parity rule ${rule}: ${text}")
    set(_fail 1 PARENT_SCOPE)
endfunction()

# Read a source file with `\r` and `//` comments removed.
function(_read path out)
    file(READ "${path}" _t)
    string(REPLACE "\r" "" _t "${_t}")
    string(REGEX REPLACE "//[^\n]*" "" _t "${_t}")
    set(${out} "${_t}" PARENT_SCOPE)
endfunction()

# `_obs_only(text out err)`: `text` as the LYRA_OBSERVATORY=ON build
# compiles it (see the header); shared with mainwindow_include.cmake.
include("${CMAKE_CURRENT_LIST_DIR}/obs_only.cmake")

# Line number (1-based) of character offset `pos` in `text`.
function(_line_of text pos out)
    string(SUBSTRING "${text}" 0 ${pos} _pre)
    string(REGEX MATCHALL "\n" _nl "${_pre}")
    list(LENGTH _nl _n)
    math(EXPR _n "${_n} + 1")
    set(${out} ${_n} PARENT_SCOPE)
endfunction()

# The body of `<Class>::<fn>(`: from its definition line to the first `}` in
# column 0.  Empty when not found.
function(_body text qual out)
    set(${out} "" PARENT_SCOPE)
    string(REGEX MATCH "\n[A-Za-z_][A-Za-z0-9_ :*&<>]*${qual}\\(|\n${qual}\\(" _def "\n${text}")
    if(NOT _def)
        return()
    endif()
    string(FIND "\n${text}" "${_def}" _s)
    string(SUBSTRING "\n${text}" ${_s} -1 _rest)
    string(FIND "${_rest}" "\n}" _e)
    if(_e EQUAL -1)
        return()
    endif()
    string(SUBSTRING "${_rest}" 0 ${_e} _b)
    set(${out} "${_b}" PARENT_SCOPE)
endfunction()

# Every class built in `text`, one list entry per match (duplicates kept).
function(_extract text out)
    set(_cls "")
    string(REGEX MATCHALL "(^|[^A-Za-z0-9_])new[ \t]+([A-Za-z_][A-Za-z0-9_:]*)[ \t]*[({]" _m "\n${text}")
    foreach(_x IN LISTS _m)
        string(REGEX REPLACE "^.*new[ \t]+([A-Za-z_][A-Za-z0-9_:]*).*$" "\\1" _n "${_x}")
        list(APPEND _cls "${_n}")
    endforeach()
    string(REGEX MATCHALL "make_(unique|shared)<([A-Za-z_][A-Za-z0-9_:]*)" _m "${text}")
    foreach(_x IN LISTS _m)
        string(REGEX REPLACE "^make_(unique|shared)<" "" _n "${_x}")
        list(APPEND _cls "${_n}")
    endforeach()
    string(REGEX MATCHALL "Q(Gui|Core)?Application[ \t]+[a-z_]+\\(" _m "${text}")
    foreach(_x IN LISTS _m)
        string(REGEX REPLACE "[ \t].*$" "" _n "${_x}")
        list(APPEND _cls "${_n}")
    endforeach()
    set(_res "")
    foreach(_n IN LISTS _cls)
        if(_n MATCHES "^std::")
            continue()
        endif()
        string(REGEX REPLACE "^.*::" "" _n "${_n}")
        list(APPEND _res "${_n}")
    endforeach()
    set(${out} "${_res}" PARENT_SCOPE)
endfunction()

# --- G: parse the list -----------------------------------------------------
set(_keep "")
set(_dropui "")
set(_listed "")
set(_anchors "")
set(_anchors1 "")
set(_owners "")
set(_counts "")
set(_counted "")
if(NOT EXISTS "${LIST}")
    _err(G "list file not found: ${LIST}")
else()
    file(READ "${LIST}" L)
    set(_bad_char "")
    string(REGEX MATCH "[^\t\n\r -~]" _c "${L}")
    if(NOT _c STREQUAL "")
        set(_bad_char "${_c}")
        set(_what "a non-ASCII byte")
    else()
        string(REGEX MATCH "[][;]" _c "${L}")
        if(NOT _c STREQUAL "")
            set(_bad_char "${_c}")
            set(_what "`${_c}`")
        endif()
    endif()
    if(NOT _bad_char STREQUAL "")
        string(FIND "${L}" "${_bad_char}" _p)
        _line_of("${L}" ${_p} _ln)
        _err(G "${LIST}:${_ln}: ${_what} is not allowed in the list")
    else()
        string(REPLACE "\r" "" L "${L}")
        string(REPLACE "\n" ";" _lines "${L}")
        set(_ln 0)
        foreach(_raw IN LISTS _lines)
            math(EXPR _ln "${_ln} + 1")
            string(REGEX REPLACE "#.*$" "" _t "${_raw}")
            string(STRIP "${_t}" _t)
            if(_t STREQUAL "")
                continue()
            endif()
            string(REGEX REPLACE "[ \t]+" ";" _f "${_t}")
            list(GET _f 0 _kind)
            list(LENGTH _f _nf)
            if(_kind MATCHES "^(KEEP|DROP|UI|ALLOW)$")
                if(_nf LESS 4)
                    _err(G "${LIST}:${_ln}: `${_kind}` needs <Class> <step> <reason>")
                    continue()
                endif()
                list(GET _f 1 _cls)
                if(NOT _cls MATCHES "^[A-Za-z_][A-Za-z0-9_]*$")
                    _err(G "${LIST}:${_ln}: `${_cls}` is not a class name")
                    continue()
                endif()
                if(_cls IN_LIST _listed)
                    _err(G "${LIST}:${_ln}: class `${_cls}` is listed twice")
                    continue()
                endif()
                if(_kind STREQUAL "KEEP")
                    list(GET _f 3 _own)
                    if(NOT _own MATCHES "^owner=(main|host|mw)(,(main|host|mw))*$" OR _nf LESS 5)
                        _err(G "${LIST}:${_ln}: KEEP needs <Class> <step> owner=<main|host|mw,...> <reason>")
                        continue()
                    endif()
                    string(REGEX REPLACE "^owner=" "" _own "${_own}")
                    string(REPLACE "," "+" _own "${_own}")
                    list(APPEND _owners "${_cls}=${_own}")
                endif()
                list(APPEND _listed "${_cls}")
                if(_kind STREQUAL "KEEP")
                    list(APPEND _keep "${_cls}")
                elseif(_kind MATCHES "^(DROP|UI)$")
                    list(APPEND _dropui "${_cls}")
                endif()
            elseif(_kind MATCHES "^ANCHOR1?$")
                string(REGEX REPLACE "^ANCHOR1?[ \t]+" "" _a "${_t}")
                if(_nf LESS 2 OR _a STREQUAL "")
                    _err(G "${LIST}:${_ln}: ${_kind} needs a text")
                    continue()
                endif()
                list(APPEND _anchors "${_a}")
                if(_kind STREQUAL "ANCHOR1")
                    list(APPEND _anchors1 "${_a}")
                endif()
            elseif(_kind STREQUAL "COUNT")
                if(_nf LESS 4)
                    _err(G "${LIST}:${_ln}: COUNT needs <Class> <n> <reason>")
                    continue()
                endif()
                list(GET _f 1 _cls)
                list(GET _f 2 _n)
                if(NOT _cls MATCHES "^[A-Za-z_][A-Za-z0-9_]*$" OR NOT _n MATCHES "^[0-9]+$")
                    _err(G "${LIST}:${_ln}: COUNT needs a class name and a whole number")
                    continue()
                endif()
                if(_cls IN_LIST _counted)
                    _err(G "${LIST}:${_ln}: COUNT for `${_cls}` is given twice")
                    continue()
                endif()
                list(APPEND _counted "${_cls}")
                list(APPEND _counts "${_cls}=${_n}")
            else()
                _err(G "${LIST}:${_ln}: unknown status `${_kind}`")
            endif()
        endforeach()
    endif()
endif()

# A COUNT must name a listed class, else `COUNT X 0` passes vacuously.
foreach(_c IN LISTS _counted)
    if(NOT _c IN_LIST _listed)
        _err(G "COUNT for `${_c}`, which has no KEEP/DROP/UI/ALLOW line")
    endif()
endforeach()

# A broken list would flood rules A and B with every class, so stop at G.
if(_fail)
    message(FATAL_ERROR "composition_parity: failed (fix the list errors above first)")
endif()

# --- the composition set ---------------------------------------------------
_read("${ROOT}/src/main.cpp" M)
_obs_only("${M}" M _obsErr)
if(_obsErr)
    _err(G "src/main.cpp: ${_obsErr}")
endif()
file(GLOB_RECURSE _engine_files LIST_DIRECTORIES false
     "${ROOT}/src/engine/*.h" "${ROOT}/src/engine/*.cpp")
list(SORT _engine_files)
set(E "")
foreach(_ef IN LISTS _engine_files)
    _read("${_ef}" _t)
    string(APPEND E "\n${_t}")
endforeach()

set(_mw_root "new lyra::ui::MainWindow(")
set(_eh_root "new lyra::engine::EngineHost(")
string(FIND "${M}" "${_mw_root}" _mwPos)
string(FIND "${M}" "${_eh_root}" _ehPos)

set(MWB "")
set(MWALL "")
if(NOT _mwPos EQUAL -1)
    _read("${ROOT}/src/mainwindow.cpp" MWALL)
    foreach(_fn MainWindow buildDocks buildMenus buildToolbar restoreLayout initLayoutUndo)
        _body("${MWALL}" "MainWindow::${_fn}" _b)
        if(_b STREQUAL "")
            _err(G "body of MainWindow::${_fn} not found in src/mainwindow.cpp")
        endif()
        string(APPEND MWB "\n${_b}")
    endforeach()
endif()
# A missing body would fail rule B for every class built in it, so stop here.
if(_fail)
    message(FATAL_ERROR "composition_parity: failed (fix the errors above first)")
endif()

_extract("${M}" _x_main)
_extract("${E}" _x_engine)
_extract("${MWB}" _x_mw)
set(_x_all ${_x_main} ${_x_engine} ${_x_mw})
set(_x_set ${_x_all})
list(REMOVE_DUPLICATES _x_set)

# --- A, B, C ---------------------------------------------------------------
foreach(_c IN LISTS _x_set)
    if(NOT _c IN_LIST _listed)
        _err(A "class `${_c}` is built in the composition but not listed - add KEEP/DROP/UI/ALLOW with a reason")
    endif()
endforeach()
foreach(_c IN LISTS _keep)
    if(NOT _c IN_LIST _x_set)
        _err(B "KEEP class `${_c}` is no longer built anywhere in the composition")
    endif()
endforeach()
foreach(_c IN LISTS _x_engine)
    if(_c IN_LIST _dropui)
        _err(C "DROP/UI class `${_c}` is built in src/engine/**")
    endif()
endforeach()

# --- D: anchors over whole files -------------------------------------------
set(_anchor_text "${M}\n${E}\n${MWALL}")
foreach(_a IN LISTS _anchors)
    string(FIND "${_anchor_text}" "${_a}" _p)
    if(_p EQUAL -1)
        _err(D "anchor `${_a}` not found in the composition files")
    endif()
endforeach()

# --- E: counts -------------------------------------------------------------
foreach(_cn IN LISTS _counts)
    string(REGEX REPLACE "=.*$" "" _c "${_cn}")
    string(REGEX REPLACE "^.*=" "" _want "${_cn}")
    set(_got 0)
    foreach(_x IN LISTS _x_all)
        if(_x STREQUAL _c)
            math(EXPR _got "${_got} + 1")
        endif()
    endforeach()
    if(NOT _got EQUAL _want)
        _err(E "COUNT ${_c}: expected ${_want} construction sites, found ${_got}")
    endif()
endforeach()

# --- F: start-up order and the TX rack -------------------------------------
set(_apply "profiles->applyDefaultAtStartup(")
string(FIND "${M}" "${_apply}" _applyPos)
# Ticket 07: the apply may live in EngineHost::start instead.  Then the host
# root's position stands for it only if main.cpp calls host->start( after
# building the host: a start() that runs before the constructor cannot be.
set(_hostApply FALSE)
if(_applyPos EQUAL -1 AND NOT _ehPos EQUAL -1)
    _body("${E}" "EngineHost::start" _startBody)
    string(FIND "${_startBody}" "${_apply}" _sa)
    string(FIND "${M}" "host->start(" _hsPos)
    if(_startBody STREQUAL "")
        _err(F "`${_apply}` is not in main.cpp and EngineHost::start has no body")
    elseif(_sa EQUAL -1)
        _err(F "`${_apply}` is in neither main.cpp nor the body of EngineHost::start")
    elseif(_hsPos EQUAL -1 OR NOT _ehPos LESS _hsPos)
        _err(F "main.cpp must call `host->start(` after `${_eh_root}` (start() applies the startup profile)")
    else()
        set(_hostApply TRUE)
        set(_applyPos ${_hsPos})
    endif()
endif()
# Every root main.cpp builds (MainWindow, EngineHost, or both while Phase 1
# moves services) must come before the apply.  Each rack model must be built
# in exactly one root's constructor body, so a move from one root to the
# other passes without editing this script, and a half-done move does not.
if(_mwPos EQUAL -1 AND _ehPos EQUAL -1)
    _err(F "main.cpp builds neither `${_mw_root}` nor `${_eh_root}`")
elseif(_applyPos EQUAL -1)
    if(NOT _fail)
        _err(F "`${_apply}` not found in main.cpp")
    endif()
else()
    if(NOT _mwPos EQUAL -1 AND NOT _mwPos LESS _applyPos)
        _err(F "`${_mw_root}` must come before `${_apply}` in main.cpp")
    endif()
    if(NOT _ehPos EQUAL -1 AND NOT _ehPos LESS _applyPos)
        _err(F "`${_eh_root}` must come before `${_apply}` in main.cpp")
    endif()
endif()
if(EXISTS "${ROOT}/src/engine/EngineHost.cpp")
    if(_ehPos EQUAL -1)
        _err(F "src/engine/EngineHost.cpp exists but main.cpp does not build `${_eh_root}`")
    elseif(NOT _mwPos EQUAL -1 AND NOT _ehPos LESS _mwPos)
        _err(F "`${_eh_root}` must come before `${_mw_root}` in main.cpp")
    endif()
endif()
set(_mwBody "")
set(_ehBody "")
if(NOT _mwPos EQUAL -1)
    _body("${MWALL}" "MainWindow::MainWindow" _mwBody)
    if(_mwBody STREQUAL "")
        _err(F "constructor body MainWindow::MainWindow not found")
    endif()
endif()
if(NOT _ehPos EQUAL -1)
    _body("${E}" "EngineHost::EngineHost" _ehBody)
    if(_ehBody STREQUAL "")
        _err(F "constructor body EngineHost::EngineHost not found")
    endif()
endif()
if(NOT _mwPos EQUAL -1 OR NOT _ehPos EQUAL -1)
    foreach(_r "new EqModel(EqModel::Side::Tx" "new SpeechModel(" "new CombinatorModel(" "new PlateModel(")
        set(_in 0)
        foreach(_rb _mwBody _ehBody)
            string(FIND "${${_rb}}" "${_r}" _p)
            if(NOT _p EQUAL -1)
                math(EXPR _in "${_in} + 1")
            endif()
        endforeach()
        if(_in EQUAL 0)
            _err(F "`${_r}` is not in a root constructor body (the TX rack must exist before the profile apply)")
        elseif(_in GREATER 1)
            _err(F "`${_r}` is in both the MainWindow and the EngineHost constructor (exactly one may build it)")
        endif()
    endforeach()
endif()

# --- H: once-only anchors --------------------------------------------------
foreach(_a IN LISTS _anchors1)
    set(_rest "${_anchor_text}")
    set(_n 0)
    string(LENGTH "${_a}" _alen)
    while(TRUE)
        string(FIND "${_rest}" "${_a}" _p)
        if(_p EQUAL -1)
            break()
        endif()
        math(EXPR _n "${_n} + 1")
        math(EXPR _p "${_p} + ${_alen}")
        string(SUBSTRING "${_rest}" ${_p} -1 _rest)
    endwhile()
    if(NOT _n EQUAL 1)
        _err(H "ANCHOR1 `${_a}` occurs ${_n} times in the composition files (exactly once required)")
    endif()
endforeach()

# --- I: owners -------------------------------------------------------------
foreach(_ow IN LISTS _owners)
    string(REGEX REPLACE "=.*$" "" _c "${_ow}")
    string(REGEX REPLACE "^.*=" "" _want "${_ow}")
    set(_got "")
    if(_c IN_LIST _x_main)
        list(APPEND _got main)
    endif()
    if(_c IN_LIST _x_engine)
        list(APPEND _got host)
    endif()
    if(_c IN_LIST _x_mw)
        list(APPEND _got mw)
    endif()
    string(REPLACE "+" ";" _wantl "${_want}")
    list(SORT _wantl)
    list(SORT _got)
    if(NOT "${_wantl}" STREQUAL "${_got}")
        string(REPLACE ";" "," _w "${_wantl}")
        string(REPLACE ";" "," _g "${_got}")
        if(_g STREQUAL "")
            set(_g "nowhere")
        endif()
        _err(I "KEEP `${_c}` has owner=${_w} but is built in ${_g}")
    endif()
endforeach()

if(_fail)
    message(FATAL_ERROR "composition_parity: failed (see the rule errors above)")
endif()
list(LENGTH _listed _nl)
list(LENGTH _anchors _na)
list(LENGTH _anchors1 _na1)
list(LENGTH _x_set _nx)
message(STATUS "composition_parity: ok (${_nl} classes listed, ${_nx} built, ${_na} anchors, ${_na1} once-only)")
