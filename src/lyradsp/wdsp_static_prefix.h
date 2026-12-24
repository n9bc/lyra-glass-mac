// Force-included into every static build of the WDSP 2.11 sources.
// Static builds of the 2.11 sources export nothing, so __declspec(a) maps to
// nothing here; the dylib build maps the same macro to default visibility
// instead.
#define __declspec(a)
