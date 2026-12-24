# The PA hold must be with the radio before START and before its CW keyer is armed:
# with TX off a key in the KEY jack would otherwise transmit as the link comes up.
# The C&C frames have to begin from the top as well, or after a reconnect the keyer's
# frame can go out ahead of the PA's.  What startRadio_() sends is checked byte for
# byte by cw_protection_connect_frames; here that every START goes through it, and
# that nothing of open()'s own comes before.
#   cmake -DSRC=<src dir> -P pa_hold_before_keying.cmake
file(READ "${SRC}/hl2_stream.cpp" text)
function(in_order name signature)
    string(FIND "${text}" "${signature}" start)
    if(start EQUAL -1)
        message(FATAL_ERROR "${name} not found")
    endif()
    string(SUBSTRING "${text}" ${start} -1 body)
    string(FIND "${body}" "\n}\n" end)
    string(SUBSTRING "${body}" 0 ${end} body)
    set(before -1)
    set(previous "the start of ${name}")
    foreach(step IN LISTS ARGN)
        string(FIND "${body}" "${step}" at)
        if(at EQUAL -1)
            message(FATAL_ERROR "${name} has no \"${step}\"")
        endif()
        if(NOT at GREATER before)
            message(FATAL_ERROR "${name}: \"${step}\" has to come after ${previous}")
        endif()
        set(before ${at})
        set(previous "\"${step}\"")
    endforeach()
endfunction()
in_order("open()" "void HL2Stream::open("
    "lyra::wire::metis_wire_bind("
    "buildControlPacket(true)"
    "\n    if (!startRadio_(sendStart)) return\\;"
    "\n    ep6Thread_.start("
    "\n    lyra::wire::restart_control_frames()\\;"
    "_beginthreadex_proc_type>(&lyra::wire::sendProtocol1Samples)")
in_order("startRadio_()" "bool HL2Stream::startRadio_("
    "\n    syncKeyBlock_()\\;"
    "\n    applyPaWire()\\;"
    "\n    lyra::wire::XmitBit ="
    "\n    applyCwConfigToPrn()\\;"
    "\n    applyCwKeyerEnable()\\;"
    "\n    lyra::wire::send_pa_frame("
    "\n    if (!sendStart()) return false\\;")
# No other START, in this file or another.
file(GLOB_RECURSE sources "${SRC}/*.cpp" "${SRC}/*.mm" "${SRC}/*.h")
set(starts 0)
foreach(source IN LISTS sources)
    file(READ "${source}" text)
    string(REGEX MATCHALL "buildControlPacket\\((true|start|on)\\)" found "${text}")
    list(LENGTH found n)
    math(EXPR starts "${starts} + ${n}")
endforeach()
if(NOT starts EQUAL 1)
    message(FATAL_ERROR "START is sent from ${starts} places, not from open() alone")
endif()
