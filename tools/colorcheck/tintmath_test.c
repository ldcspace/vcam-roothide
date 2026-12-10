#include "tintmath.h"

#include <assert.h>
#include <math.h>
#include <stdio.h>

static void assert_no_bias(CPTintGains gains)
{
    assert(gains.br == 0.0f && gains.bg == 0.0f && gains.bb == 0.0f);
}

static void assert_neutral(CPTintGains gains)
{
    assert(gains.gr == 1.0f && gains.gg == 1.0f && gains.gb == 1.0f);
    assert_no_bias(gains);
}

static void test_gains(void)
{
    for (int mode = 0; mode < 4; ++mode) {
        assert_neutral(CPTintGainsFor(mode, 1.0f, 0.0f, 0.0f, 0.0f));
        assert_neutral(CPTintGainsFor(mode, 1.0f, 0.0f, 0.0f, -0.1f));
    }

    CPTintGains gains = CPTintGainsFor(0, 1.0f, 0.0f, 0.0f, 1.0f);
    assert(gains.gr > 1.0f && gains.gr <= 2.2f);
    assert(gains.gg < 1.0f && gains.gb < 1.0f);
    assert(gains.gr == 2.2f && gains.gg == 0.25f && gains.gb == 0.25f);
    assert_no_bias(gains);
    assert_neutral(CPTintGainsFor(0, 0.0f, 0.0f, 0.0f, 1.0f));
    assert_neutral(CPTintGainsFor(0, 0.1f, 0.0f, 0.0f, 1.0f));

    const CPTintGains follow = CPTintGainsFor(0, 0.6f, 0.4f, 0.2f, 0.5f);
    assert(fabsf(follow.gr - 1.2f) < 1e-6f);
    assert(fabsf(follow.gg - 1.0f) < 1e-6f);
    assert(fabsf(follow.gb - 0.8f) < 1e-6f);
    gains = CPTintGainsFor(42, 0.6f, 0.4f, 0.2f, 0.5f);
    assert(gains.gr == follow.gr && gains.gg == follow.gg && gains.gb == follow.gb);
    assert_no_bias(gains);

    gains = CPTintGainsFor(1, 0.6f, 0.4f, 0.2f, 1.0f);
    assert(gains.gr > gains.gg && gains.gr > gains.gb);
    assert_no_bias(gains);
    gains = CPTintGainsFor(1, 0.1f, 0.7f, 0.2f, 1.0f);
    assert(gains.gg > gains.gr && gains.gg > gains.gb);
    gains = CPTintGainsFor(1, 0.1f, 0.2f, 0.7f, 1.0f);
    assert(gains.gb > gains.gr && gains.gb > gains.gg);
    gains = CPTintGainsFor(1, 0.7f, 0.7f, 0.7f, 1.0f);
    assert(gains.gr > gains.gg && gains.gg == gains.gb);

    gains = CPTintGainsFor(2, 1.0f, 0.0f, 0.0f, 1.0f);
    assert(gains.gr == 1.0f && gains.gg == 1.0f && gains.gb == 1.0f);
    assert(gains.br == 0.25f && gains.bg == -0.25f && gains.bb == -0.25f);

    gains = CPTintGainsFor(3, 0.0f, 1.0f, 0.0f, 0.6f);
    assert(gains.gr > 1.5f && gains.gg == gains.gb && gains.gg < 1.0f);
    assert_no_bias(gains);
    gains = CPTintGainsFor(3, 1.0f, 0.0f, 0.0f, 0.1f);
    const CPTintGains forced_floor = CPTintGainsFor(3, 0.0f, 0.0f, 1.0f, 0.5f);
    assert(fabsf(gains.gr - 1.6f) < 1e-6f && fabsf(gains.gg - 0.65f) < 1e-6f);
    assert(gains.gr == forced_floor.gr && gains.gg == forced_floor.gg
           && gains.gb == forced_floor.gb);
    assert_no_bias(gains);
}

static void test_steps(void)
{
    assert(CPZoomStep(4.0f, +0.1f) == 4.0f);
    assert(CPZoomStep(1.0f, -0.1f) == 1.0f);
    assert(CPPanStep(1.0f, +0.05f) == 1.0f);
    assert(CPPanStep(-1.0f, -0.05f) == -1.0f);

    assert(CPZoomStep(3.95f, +0.1f) == 4.0f);
    assert(CPPanStep(-0.98f, -0.05f) == -1.0f);
    assert(fabsf(CPZoomStep(2.0f, +0.1f) - 2.1f) < 1e-6f);
    assert(fabsf(CPZoomStep(2.0f, -0.1f) - 1.9f) < 1e-6f);
    assert(fabsf(CPPanStep(0.0f, +0.05f) - 0.05f) < 1e-6f);
    assert(fabsf(CPPanStep(0.0f, -0.05f) + 0.05f) < 1e-6f);

    assert(CPZoomStep(NAN, +0.1f) == 1.0f);
    assert(CPZoomStep(2.0f, NAN) == 1.0f);
    assert(CPPanStep(NAN, -0.05f) == 0.0f);
    assert(CPPanStep(0.5f, NAN) == 0.0f);
}

int main(void)
{
    static const char *const modes[] = {"follow", "tricolor", "bias", "forced-red"};

    test_gains();
    test_steps();

    puts("Sample (1, 0, 0), amount=1:");
    for (int mode = 0; mode < 4; ++mode) {
        const CPTintGains gains = CPTintGainsFor(mode, 1.0f, 0.0f, 0.0f, 1.0f);
        printf("%s: gains=(%.3f, %.3f, %.3f) bias=(%.3f, %.3f, %.3f)\n",
               modes[mode], gains.gr, gains.gg, gains.gb,
               gains.br, gains.bg, gains.bb);
    }
    puts("All tintmath tests passed.");
    return 0;
}
