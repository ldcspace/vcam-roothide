#include "tintmath.h"

#include <math.h>

static float clampf(float value, float low, float high)
{
    if (value < low)
        return low;
    if (value > high)
        return high;
    return value;
}

CPTintGains CPTintGainsFor(int mode, float r, float g, float b, float amount)
{
    const CPTintGains neutral = {1.0f, 1.0f, 1.0f, 0.0f, 0.0f, 0.0f};
    CPTintGains result = neutral;

    if (amount <= 0.0f)
        return neutral;

    switch (mode) {
    case 1: {
        const float main_gain = 1.0f + 0.9f * amount;
        const float other_gain = 1.0f - 0.55f * amount;
        result.gr = result.gg = result.gb = other_gain;
        if (r >= g && r >= b)
            result.gr = main_gain;
        else if (g >= b)
            result.gg = main_gain;
        else
            result.gb = main_gain;
        break;
    }
    case 2:
        result.br = (r - 0.5f) * amount * 0.5f;
        result.bg = (g - 0.5f) * amount * 0.5f;
        result.bb = (b - 0.5f) * amount * 0.5f;
        break;
    case 3: {
        const float a = fmaxf(amount, 0.5f);
        result.gr = 1.0f + 1.2f * a;
        result.gg = result.gb = 1.0f - 0.7f * a;
        break;
    }
    case 0:
    default: {
        const float mean = (r + g + b) / 3.0f;
        if (mean < 0.04f)
            return neutral;
        const float k = amount * 0.8f / mean;
        result.gr = 1.0f + (r - mean) * k;
        result.gg = 1.0f + (g - mean) * k;
        result.gb = 1.0f + (b - mean) * k;
        break;
    }
    }

    result.gr = clampf(result.gr, 0.25f, 2.2f);
    result.gg = clampf(result.gg, 0.25f, 2.2f);
    result.gb = clampf(result.gb, 0.25f, 2.2f);
    return result;
}

static float step(float value, float delta, float low, float high, float fallback)
{
    if (isnan(value) || isnan(delta))
        return fallback;
    const float next = value + delta;
    return isnan(next) ? fallback : clampf(next, low, high);
}

float CPZoomStep(float zoom, float delta)
{
    return step(zoom, delta, 1.0f, 4.0f, 1.0f);
}

float CPPanStep(float pan, float delta)
{
    return step(pan, delta, -1.0f, 1.0f, 0.0f);
}
