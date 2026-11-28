/* Force-included into every Lua source file (build.zig: -include moon_detmath.h).
 *
 * Determinism: Lua's math library must call the transcendental functions of src/core/detmath.zig
 * (moon_sin, ...), which compute the same bits on every target. The system <math.h> is included
 * first, untouched (glibc builds its prototypes by pasting names into other macros, so renaming
 * `sin` before it is read breaks it); its include guard keeps later #include <math.h> lines from
 * reading it again, so the renames below apply to Lua's own code only. */
#ifndef MOON_DETMATH_H
#define MOON_DETMATH_H

#include <math.h>

double moon_sin(double x);
double moon_cos(double x);
double moon_tan(double x);
double moon_asin(double x);
double moon_acos(double x);
double moon_atan(double x);
double moon_atan2(double y, double x);
double moon_exp(double x);
double moon_log(double x);
double moon_log2(double x);
double moon_log10(double x);
double moon_pow(double x, double y);

#undef sin
#undef cos
#undef tan
#undef asin
#undef acos
#undef atan
#undef atan2
#undef exp
#undef log
#undef log2
#undef log10
#undef pow

#define sin moon_sin
#define cos moon_cos
#define tan moon_tan
#define asin moon_asin
#define acos moon_acos
#define atan moon_atan
#define atan2 moon_atan2
#define exp moon_exp
#define log moon_log
#define log2 moon_log2
#define log10 moon_log10
#define pow moon_pow

#endif
