# HL2Stream::close() must drop the wire key (XmitBit) before it announces that
# TX ended: the announcement gives TX audio back to the operator's mic, and the
# EP2 writer sends TX audio for as long as XmitBit is set.
#   cmake -DSRC=<src dir> -P close_unkeys_wire_first.cmake
file(READ "${SRC}/hl2_stream.cpp" text)
string(FIND "${text}" "void HL2Stream::close()" start)
if(start EQUAL -1)
    message(FATAL_ERROR "HL2Stream::close() not found")
endif()
string(SUBSTRING "${text}" ${start} -1 body)
string(FIND "${body}" "\n}\n" end)
string(SUBSTRING "${body}" 0 ${end} body)
string(FIND "${body}" "lyra::wire::XmitBit = 0;" unkey)
string(FIND "${body}" "emit moxActiveChanged(false)" announce)
if(announce EQUAL -1)
    message(FATAL_ERROR "close() no longer announces the end of TX")
endif()
if(unkey EQUAL -1 OR unkey GREATER announce)
    message(FATAL_ERROR "close() announces the end of TX while the wire is still keyed")
endif()
