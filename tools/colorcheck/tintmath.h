#ifndef TINTMATH_H
#define TINTMATH_H

typedef struct {
    float gr, gg, gb;    /* Per-channel multipliers; 1.0 is neutral. */
    float br, bg, bb;    /* Per-channel offsets in normalized color units. */
} CPTintGains;

/* Modes: 0=follow, 1=tricolor, 2=bias, 3=forced-red; others use follow.
 * r, g, b, and amount are in [0, 1]. Nonpositive amount is neutral.
 * Tricolor ties choose the first channel in red, green, blue order. */
CPTintGains CPTintGainsFor(int mode, float r, float g, float b, float amount);

/* Adds delta (typically +/-0.1), clamped to [1, 4]. NaN defaults to 1. */
float CPZoomStep(float zoom, float delta);

/* Adds delta (typically +/-0.05), clamped to [-1, 1]. NaN defaults to 0. */
float CPPanStep(float pan, float delta);

#endif
