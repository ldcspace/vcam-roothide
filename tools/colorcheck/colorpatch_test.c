#define _POSIX_C_SOURCE 200809L
#ifdef NDEBUG
#undef NDEBUG
#endif

#include "VCamColorPatch.h"

#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

/* The backing bytes must remain alive until the returned image is released. */
static CGImageRef make_image(const uint8_t *pixels, size_t width, size_t height)
{
    const size_t stride = width * 4;
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    assert(space != NULL);
    CGDataProviderRef provider = CGDataProviderCreateWithData(
        NULL, pixels, stride * height, NULL);
    assert(provider != NULL);
    CGImageRef image = CGImageCreate(
        width, height, 8, 32, stride, space,
        kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst,
        provider, NULL, false, kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    CGColorSpaceRelease(space);
    assert(image != NULL);
    return image;
}

static void set_pixel(uint8_t *p, uint8_t r, uint8_t g, uint8_t b, uint8_t a)
{
    p[0] = b;
    p[1] = g;
    p[2] = r;
    p[3] = a;
}

static void expect_rgb(CGImageRef image, double x, double y, int patch,
                       float r, float g, float b)
{
    float rgb[3];
    assert(CP_AveragePatchRGB(image, x, y, patch, rgb));
    assert(fabsf(rgb[0] - r) <= 0.01f);
    assert(fabsf(rgb[1] - g) <= 0.01f);
    assert(fabsf(rgb[2] - b) <= 0.01f);
}

static void test_average(void)
{
    enum { SIDE = 32 };
    uint8_t pixels[SIDE * SIDE * 4];
    for (int i = 0; i < SIDE * SIDE; ++i) {
        set_pixel(pixels + i * 4, 255, 0, 0, 255);
    }
    CGImageRef image = make_image(pixels, SIDE, SIDE);
    expect_rgb(image, 0.0, 0.0, 8, 1, 0, 0);
    expect_rgb(image, 0.37, 0.81, 8, 1, 0, 0);
    expect_rgb(image, 1.0, 1.0, 8, 1, 0, 0);
    expect_rgb(image, 0.5, 0.5, 0, 1, 0, 0);
    expect_rgb(image, 0.5, 0.5, 100, 1, 0, 0);
    CGImageRelease(image);

    for (int y = 0; y < SIDE; ++y) {
        for (int x = SIDE / 2; x < SIDE; ++x) {
            set_pixel(pixels + (y * SIDE + x) * 4, 0, 0, 255, 255);
        }
    }
    image = make_image(pixels, SIDE, SIDE);
    expect_rgb(image, 0.1, 0.5, 5, 1, 0, 0);
    expect_rgb(image, 0.9, 0.5, 5, 0, 0, 1);
    expect_rgb(image, -1.0, 0.5, 5, 1, 0, 0);
    expect_rgb(image, 2.0, 0.5, 5, 0, 0, 1);
    CGImageRelease(image);

    for (int y = 0; y < SIDE; ++y) {
        for (int x = 0; x < SIDE; ++x) {
            set_pixel(pixels + (y * SIDE + x) * 4, x == 0 ? 255 : 0,
                      0, x == 0 ? 0 : 255, 255);
        }
    }
    image = make_image(pixels, SIDE, SIDE);
    expect_rgb(image, 0.0, 0.5, 9, 0.2f, 0, 0.8f);
    CGImageRelease(image);

    for (int y = 0; y < SIDE; ++y) {
        for (int x = 0; x < SIDE; ++x) {
            set_pixel(pixels + (y * SIDE + x) * 4, 0,
                      y < SIDE / 2 ? 255 : 0, y < SIDE / 2 ? 0 : 255, 255);
        }
    }
    image = make_image(pixels, SIDE, SIDE);
    expect_rgb(image, 0.5, 0.1, 8, 0, 1, 0);
    expect_rgb(image, 0.5, 0.9, 8, 0, 0, 1);
    CGImageRelease(image);

    float rgb[3];
    assert(!CP_AveragePatchRGB(NULL, 0.5, 0.5, 8, rgb));
    image = make_image(pixels, 4, 4);
    assert(!CP_AveragePatchRGB(image, 0.5, 0.5, 8, rgb));
    CGImageRelease(image);

    memset(pixels, 0, sizeof pixels);
    image = make_image(pixels, SIDE, SIDE);
    assert(!CP_AveragePatchRGB(image, 0.5, 0.5, 8, rgb));
    CGImageRelease(image);

    for (int i = 0; i < SIDE * SIDE; ++i) {
        if (i % 2 == 0) {
            set_pixel(pixels + i * 4, 0, 255, 0, 255);
        } else {
            set_pixel(pixels + i * 4, 254, 0, 0, 254);
        }
    }
    image = make_image(pixels, SIDE, SIDE);
    expect_rgb(image, 0.5, 0.5, 8, 0, 1, 0);
    CGImageRelease(image);
    puts("PASS: CP_AveragePatchRGB");
}

static void test_tint(void)
{
    enum { WIDTH = 19, HEIGHT = 2, STRIDE = WIDTH * 4 + 5 };
    uint8_t pixels[HEIGHT * STRIDE];
    uint8_t before[sizeof pixels];
    memset(pixels, 0xA5, sizeof pixels);
    for (int y = 0; y < HEIGHT; ++y) {
        for (int x = 0; x < WIDTH; ++x) {
            set_pixel(pixels + y * STRIDE + x * 4, 128, 128, 128,
                      (uint8_t)((y * WIDTH + x) * 51));
        }
    }
    memcpy(before, pixels, sizeof pixels);
    CP_ApplyTintBGRA(pixels, WIDTH, HEIGHT, STRIDE, 0.5f, -1, 1, 0);
    assert(memcmp(pixels, before, sizeof pixels) == 0);

    CP_ApplyTintBGRA(pixels, WIDTH, HEIGHT, STRIDE, 0.5f, 0, 0, 1);
    for (int y = 0; y < HEIGHT; ++y) {
        for (int x = 0; x < WIDTH; ++x) {
            const uint8_t *p = pixels + y * STRIDE + x * 4;
            assert(p[2] > p[1]);
            assert(abs((int)p[2] - 192) <= 1);
            assert(abs((int)p[0] - 128) <= 3);
            assert(abs((int)p[1] - 128) <= 3);
            assert(p[3] == before[y * STRIDE + x * 4 + 3]);
        }
        assert(memcmp(pixels + y * STRIDE + 4 * WIDTH,
                      before + y * STRIDE + 4 * WIDTH, STRIDE - 4 * WIDTH) == 0);
    }

    /* Check the formula across vector blocks, row padding, and a scalar tail. */
    for (int row = 0; row < HEIGHT; ++row) {
        for (int x = 0; x < WIDTH; ++x) {
            int i = row * WIDTH + x;
            set_pixel(pixels + row * STRIDE + x * 4, (uint8_t)(250 + 13 * i),
                      (uint8_t)(180 + 27 * i), (uint8_t)(20 + 41 * i), (uint8_t)i);
        }
    }
    memcpy(before, pixels, sizeof pixels);
    CP_ApplyTintBGRA(pixels, WIDTH, HEIGHT, STRIDE, 1, -1, 0.5f, 1);
    for (int row = 0; row < HEIGHT; ++row) {
        for (int x = 0; x < WIDTH; ++x) {
            const uint8_t *q = before + row * STRIDE + x * 4;
            const uint8_t *p = pixels + row * STRIDE + x * 4;
            const float y = (0.299f * q[2] + 0.587f * q[1] + 0.114f * q[0]) / 255.0f;
            const float offset = (1.0f - fabsf(y - 0.5f) * 0.8f) * 127.5f;
            assert(fabsf(p[0] - fminf(q[0] + offset * 0.5f, 255)) <= 1.0f);
            assert(fabsf(p[1] - fmaxf(q[1] - offset, 0)) <= 1.0f);
            assert(fabsf(p[2] - fminf(q[2] + offset, 255)) <= 1.0f);
            assert(p[3] == q[3]);
        }
        assert(memcmp(pixels + row * STRIDE + 4 * WIDTH,
                      before + row * STRIDE + 4 * WIDTH, STRIDE - 4 * WIDTH) == 0);
    }
    puts("PASS: CP_ApplyTintBGRA");
}

static void benchmark_tint(void)
{
    enum { WIDTH = 1920, HEIGHT = 1080, STRIDE = WIDTH * 4 };
    const size_t bytes = (size_t)HEIGHT * STRIDE;
    uint8_t *pixels = malloc(bytes);
    assert(pixels != NULL);
    uint32_t rng = 0x857A992Du;
    for (size_t i = 0; i < bytes; ++i) {
        rng ^= rng << 13;
        rng ^= rng >> 17;
        rng ^= rng << 5;
        pixels[i] = (uint8_t)rng;
    }

    struct timespec start, end;
    assert(clock_gettime(CLOCK_MONOTONIC, &start) == 0);
    CP_ApplyTintBGRA(pixels, WIDTH, HEIGHT, STRIDE, 0.5f, -0.6f, 0.3f, 1);
    assert(clock_gettime(CLOCK_MONOTONIC, &end) == 0);
    const double ms = (end.tv_sec - start.tv_sec) * 1000.0 +
                      (end.tv_nsec - start.tv_nsec) / 1000000.0;
    printf("1920x1080 BGRA tint: %.3f ms\n", ms);
    free(pixels);
}

int main(void)
{
    test_average();
    test_tint();
    benchmark_tint();
    return 0;
}
