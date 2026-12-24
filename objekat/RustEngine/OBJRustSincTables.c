// libsamplerate's sinc tables (BSD), the ones Tracktion compiles: same filter, same sound. Read by the Rust engine.
typedef float coeff_t;
#include "../../tracktion_engine/modules/3rd_party/libsamplerate/mid_qual_coeffs.h"
#include "../../tracktion_engine/modules/3rd_party/libsamplerate/high_qual_coeffs.h"
#define LEN(a) ((int) (sizeof (a) / sizeof ((a)[0])))
const float* op_sinc_table(int best, int* len, int* inc);
const float* op_sinc_table(int best, int* len, int* inc) {
    *len = best ? LEN(slow_high_qual_coeffs.coeffs) : LEN(slow_mid_qual_coeffs.coeffs);
    *inc = best ? slow_high_qual_coeffs.increment : slow_mid_qual_coeffs.increment;
    return best ? slow_high_qual_coeffs.coeffs : slow_mid_qual_coeffs.coeffs;
}
