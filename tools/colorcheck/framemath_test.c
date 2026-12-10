#include "framemath.h"

#include <float.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct {
    const char *name;
    float srcW, srcH, dstW, dstH;
    CPFitMode mode;
    float zoom, panX, panY;
    double sx, sy, tx, ty; /* expected scales and destination-space offsets */
} FrameCase;

/* Check every case before exiting, even under -DNDEBUG. A zero gap must
   produce exactly zero translation, not merely a value close to zero. */
static int check(const char *field, float actual, double expected)
{
    if (fabs((double)actual - expected) <= 4.0 * FLT_EPSILON * fabs(expected)) {
        return 0;
    }
    printf("    FAIL %s: expected %.10g, got %.10g\n", field, expected, actual);
    return 1;
}

static int run_case(const FrameCase *c)
{
    CPFrameTransform t = CPFrameCompute(c->srcW, c->srcH, c->dstW, c->dstH,
                                        c->mode, c->zoom, c->panX, c->panY);
    printf("%s: scale=%.9g scaleX=%.9g scaleY=%.9g tx=%.9g ty=%.9g\n",
           c->name, t.scale, t.scaleX, t.scaleY, t.tx, t.ty);
    /* Stretch has no single specified uniform scale. */
    int failures = c->mode == CPFitStretch ? 0 : check("scale", t.scale, c->sx);
    failures += check("scaleX", t.scaleX, c->sx);
    failures += check("scaleY", t.scaleY, c->sy);
    failures += check("tx", t.tx, c->tx);
    failures += check("ty", t.ty, c->ty);
    return failures;
}

int main(void)
{
    /* With the dimensions printed in examples 2/3, Fill scales by 1333/750.
       Hence vertical gap = -2332/3, not -333.33 as in the example text. */
    const double portraitScale = 1333.0 / 750.0;
    const double portraitGap = -2332.0 / 3.0;
    const FrameCase cases[] = {
        {"1 Fill identity", 1000,1000, 1000,1000, CPFitFill, 1,0,0, 1,1,0,0},
        {"2 Fill centered overflow", 750,1000, 1333,1000, CPFitFill, 1,0,0,
         portraitScale,portraitScale,0,portraitGap/2},
        {"3a Fill panX on zero gap", 750,1000, 1333,1000, CPFitFill, 1,1,0,
         portraitScale,portraitScale,0,portraitGap/2},
        {"3b Fill panY to edge", 750,1000, 1333,1000, CPFitFill, 1,1,1,
         portraitScale,portraitScale,0,portraitGap},
        {"4 Fill zoom out", 750,1000, 750,1000, CPFitFill, .5f,0,0,
         .5,.5,187.5,250},
        /* The centered crop starts at (250,250) in the source. The returned
           offsets map its local origin, not the uncropped source origin. */
        {"5 Fill 500x500 crop", 1000,1000, 1000,1000, CPFitFill, 2,0,0, 2,2,0,0},
        {"6 Fill horizontal overflow", 1000,500, 1000,1000, CPFitFill, 1,1,0,
         2,2,-1000,0},
        {"7a Fit centered", 1000,500, 1000,1000, CPFitFit, 1,0,0, 1,1,0,250},
        {"7b Fit panY -1", 1000,500, 1000,1000, CPFitFit, 1,0,-1, 1,1,0,0},
        {"7c Fit panY +1", 1000,500, 1000,1000, CPFitFit, 1,0,1, 1,1,0,500},
        {"8a Stretch", 1000,500, 500,1000, CPFitStretch, 1,-1,1, .5,2,0,0},
        {"8b Stretch zoom out", 1000,500, 500,1000, CPFitStretch, .5f,.5f,-.5f,
         .25,1,187.5,125},
        {"8c Stretch zoom in", 1000,500, 500,1000, CPFitStretch, 2,1,1, 1,4,0,0},
        {"9a zoom upper bound", 1000,1000, 1000,1000, CPFitFill, 99,1,1, 4,4,0,0},
        {"9b zoom lower bound; pan +9,-9", 100,100, 100,100, CPFitFill, -1,9,-9,
         .5,.5,50,0},
        {"9c pan -9,+9", 100,100, 100,100, CPFitFit, .5f,-9,9, .5,.5,0,50},
        {"9d zero source width", 0,500, 500,1000, CPFitFill, 2,1,1, 1,1,0,0},
        {"9e negative source height", 750,-1, 500,1000, CPFitFit, 2,1,1, 1,1,0,0},
        {"9f negative target width", 750,500, -1,1000, CPFitFit, 2,1,1, 1,1,0,0},
        {"9g zero target height", 750,500, 500,0, CPFitFill, 2,1,1, 1,1,0,0},
        {"Fit crop with fractional pan", 1000,500, 1000,1000, CPFitFit, 1.5f,1,.25f,
         1.5,1.5,0,312.5},
        {"Fill zoom out with mixed gaps", 2000,500, 1000,1000, CPFitFill, .75f,-.5f,.5f,
         1.5,1.5,-500,187.5},
        {"Fill zoom out exactly cancels overflow", 7,8, 29,29, CPFitFill, .875f,0,1,
         3.625,3.625,1.8125,0},
    };
    const size_t count = sizeof cases / sizeof cases[0];
    size_t failed = 0;
    for (size_t i = 0; i < count; ++i) {
        if (run_case(&cases[i]) != 0) {
            ++failed;
        }
    }
    printf("%zu of %zu cases failed.\n", failed, count);
    return failed ? EXIT_FAILURE : EXIT_SUCCESS;
}
