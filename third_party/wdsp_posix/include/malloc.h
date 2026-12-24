// Lyra — POSIX compatibility shim: <malloc.h> for building WDSP on macOS.
//
// WDSP 2.11's nnrbypass.c includes <malloc.h>.  glibc has one; macOS does
// not.  Pass through to the system header where it exists, otherwise fall
// back to <stdlib.h>.  The `_aligned_malloc` that file uses comes from this
// directory's Windows.h.
#ifndef LYRA_WDSP_POSIX_MALLOC_H
#define LYRA_WDSP_POSIX_MALLOC_H
#if defined(__has_include_next)
#  if __has_include_next(<malloc.h>)
#    include_next <malloc.h>   /* glibc has one; macOS does not */
#  endif
#endif
#include <stdlib.h>
#endif
