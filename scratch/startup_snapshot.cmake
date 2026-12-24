# Startup snapshot placement and format scan.  Run by ctest:
#   cmake -DSRC=<repo>/src -P scratch/startup_snapshot.cmake
#
# The "[txsafety]" and "[compose]" lines are logged once at launch and
# compared byte for byte across Phase 1, so where they are built and the
# order of their keys are both frozen.  Guards:
# Since ticket 07 the engine host builds them: EngineHost::start (in
# engine/EngineHost.cpp) applies the startup profile and logs both lines,
# after the constructor has built the TX rack.
# 1. In engine/EngineHost.cpp, `txSafetySnapshotLine(` and
#    `composeSnapshotLine(` each occur exactly once; main.cpp has neither.
# 2. Both occur in the body of EngineHost::start, after
#    `profiles->applyDefaultAtStartup(` (the profile apply writes the TX
#    timeout) and before the body schedules the deferred start
#    (`startRadioLayer`), which it must.
# 3. composeSnap.rackEq / rackSpeech / rackCombinator / rackPlate are each
#    assigned in that body before `profiles->applyDefaultAtStartup(` (the
#    constructor, which builds the rack, has run by then).
# 4. engine/StartupSnapshot.cpp reads nothing and formats without the
#    locale: none of QSettings, Prefs, password, apiKey, token, QLocale,
#    printf appears in it (any case).
# 5. In engine/StartupSnapshot.cpp the keys appear in golden order: 48 for
#    txSafetySnapshotLine, 7 for composeSnapshotLine.  Each key is searched
#    as `<key>=` preceded by `"` or a space, starting after the previous
#    match.  The lists below are the only copy, so a reorder has to edit
#    both files.
# `//` line comments are stripped first, so commented-out code never counts.
# (`/* */` comments are not modelled.)

if(NOT SRC)
    message(FATAL_ERROR "pass -DSRC=<repo>/src")
endif()

set(_fail 0)

file(READ "${SRC}/main.cpp" M)
string(REPLACE "\r" "" M "${M}")
string(REGEX REPLACE "//[^\n]*" "" M "${M}")

file(READ "${SRC}/engine/StartupSnapshot.cpp" F)
string(REPLACE "\r" "" F "${F}")
string(REGEX REPLACE "//[^\n]*" "" F "${F}")

file(READ "${SRC}/engine/EngineHost.cpp" H)
string(REPLACE "\r" "" H "${H}")
string(REGEX REPLACE "//[^\n]*" "" H "${H}")

# --- 1. exactly one call of each formatter, in EngineHost.cpp -------------
foreach(_fn txSafetySnapshotLine composeSnapshotLine)
    string(REGEX MATCHALL "${_fn}\\(" _hits "${H}")
    list(LENGTH _hits _n)
    if(NOT _n EQUAL 1)
        message(SEND_ERROR "startup_snapshot guard 1: expected exactly one `${_fn}(` in engine/EngineHost.cpp, found ${_n}")
        set(_fail 1)
    endif()
    string(REGEX MATCHALL "${_fn}\\(" _hits "${M}")
    list(LENGTH _hits _n)
    if(NOT _n EQUAL 0)
        message(SEND_ERROR "startup_snapshot guard 1: main.cpp calls `${_fn}(` (the engine host logs it)")
        set(_fail 1)
    endif()
endforeach()

# The body of EngineHost::start: its definition to the first `}` in column 0.
set(_body "")
string(FIND "${H}" "void EngineHost::start()" _sd)
if(_sd EQUAL -1)
    message(SEND_ERROR "startup_snapshot: `void EngineHost::start()` not found in engine/EngineHost.cpp")
    set(_fail 1)
else()
    string(SUBSTRING "${H}" ${_sd} -1 _rest)
    string(FIND "${_rest}" "\n}" _e)
    string(SUBSTRING "${_rest}" 0 ${_e} _body)
endif()

# --- 2. both calls between the profile apply and the deferred start -------
set(_apply "profiles->applyDefaultAtStartup(")
string(FIND "${_body}" "${_apply}" _applyPos)
string(FIND "${_body}" "startRadioLayer" _deferPos)
if(_applyPos EQUAL -1)
    message(SEND_ERROR "startup_snapshot: `${_apply}` not found in EngineHost::start")
    set(_fail 1)
else()
    if(_deferPos EQUAL -1)
        message(SEND_ERROR "startup_snapshot guard 2: EngineHost::start does not schedule `startRadioLayer`")
        set(_fail 1)
        string(LENGTH "${_body}" _deferPos)
    endif()
    foreach(_fn txSafetySnapshotLine composeSnapshotLine)
        string(FIND "${_body}" "${_fn}(" _p)
        if(_p EQUAL -1 OR _p LESS _applyPos OR _p GREATER _deferPos)
            message(SEND_ERROR "startup_snapshot guard 2: `${_fn}(` must sit in EngineHost::start after `${_apply}` and before the deferred start")
            set(_fail 1)
        endif()
    endforeach()

    # --- 3. rack fields assigned before the profile apply ----------------
    string(SUBSTRING "${_body}" 0 ${_applyPos} _region)
    foreach(_f rackEq rackSpeech rackCombinator rackPlate)
        string(REGEX MATCH "composeSnap\\.${_f}[ \t\n]*=[^=]" _hit "${_region}")
        if(NOT _hit)
            message(SEND_ERROR "startup_snapshot guard 3: `composeSnap.${_f}` must be assigned in EngineHost::start before `${_apply}`")
            set(_fail 1)
        endif()
    endforeach()
endif()

# --- 4. the formatter reads nothing and ignores the locale ----------------
string(TOLOWER "${F}" _lf)
foreach(_ban qsettings prefs password apikey token qlocale printf)
    string(FIND "${_lf}" "${_ban}" _p)
    if(NOT _p EQUAL -1)
        message(SEND_ERROR "startup_snapshot guard 4: engine/StartupSnapshot.cpp must not contain `${_ban}` (any case)")
        set(_fail 1)
    endif()
endforeach()

# --- 5. keys in golden order, one list per function -----------------------
set(_txKeys
    timeout_s timeout_bypass inhibit swr_protect swr_limit swr_tune swr_action fold_min_pct
    mox_delay_ms rf_delay_ms space_mox_delay_ms ptt_out_delay_ms tx_stop_delay_ms
    pa cap_w cap_armed drive_raw max_drive_pct att_on_tx att_on_tx_db
    vox vox_thr_dbfs vox_open_ms vox_hang_ms antivox antivox_dbfs
    hw_ptt space_ptt split rpt
    serial_ptt_en serial_ptt_run serial_ptt_port serial_cw_en serial_cw_run serial_cw_port
    cat1_en cat1_run cat1_bind cat2_en cat2_run cat2_bind cat3_en cat3_run cat3_bind
    tci_en tci_run tci_bind)
set(_composeKeys
    xvtr_registered agc_floor_provider rack_eq rack_speech rack_combinator rack_plate meter_models)
list(LENGTH _txKeys _ntx)
list(LENGTH _composeKeys _ncomp)
if(NOT _ntx EQUAL 48 OR NOT _ncomp EQUAL 7)
    message(SEND_ERROR "startup_snapshot guard 5: key lists must hold 48 and 7 keys (have ${_ntx} and ${_ncomp})")
    set(_fail 1)
endif()

# Each function's body runs from its definition to the next definition (or
# the end of the file); txSafetySnapshotLine is defined first.
string(FIND "${F}" "QString txSafetySnapshotLine(" _txDef)
string(FIND "${F}" "QString composeSnapshotLine(" _compDef)
if(_txDef EQUAL -1 OR _compDef EQUAL -1 OR _compDef LESS _txDef)
    message(SEND_ERROR "startup_snapshot guard 5: engine/StartupSnapshot.cpp must define txSafetySnapshotLine, then composeSnapshotLine")
    set(_fail 1)
else()
    math(EXPR _txLen "${_compDef} - ${_txDef}")
    string(SUBSTRING "${F}" ${_txDef} ${_txLen} _txBody)
    string(SUBSTRING "${F}" ${_compDef} -1 _compBody)

    foreach(_set tx comp)
        if(_set STREQUAL "tx")
            set(_rest "${_txBody}")
            set(_keys ${_txKeys})
            set(_what "txSafetySnapshotLine")
        else()
            set(_rest "${_compBody}")
            set(_keys ${_composeKeys})
            set(_what "composeSnapshotLine")
        endif()
        foreach(_k IN LISTS _keys)
            string(FIND "${_rest}" "\"${_k}=" _pq)
            string(FIND "${_rest}" " ${_k}=" _ps)
            if(_pq EQUAL -1 AND _ps EQUAL -1)
                message(SEND_ERROR "startup_snapshot guard 5: `${_k}=` missing or out of golden order in ${_what}")
                set(_fail 1)
                break()
            endif()
            if(_pq EQUAL -1)
                set(_p ${_ps})
            elseif(_ps EQUAL -1)
                set(_p ${_pq})
            elseif(_pq LESS _ps)
                set(_p ${_pq})
            else()
                set(_p ${_ps})
            endif()
            string(LENGTH "${_k}" _kl)
            math(EXPR _from "${_p} + ${_kl} + 2")
            string(SUBSTRING "${_rest}" ${_from} -1 _rest)
        endforeach()
    endforeach()
endif()

if(_fail)
    message(FATAL_ERROR "startup_snapshot: FAILED")
endif()
message(STATUS "startup_snapshot: ok")
