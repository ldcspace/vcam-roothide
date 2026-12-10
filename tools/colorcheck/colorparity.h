#ifndef COLORPARITY_H
#define COLORPARITY_H

#import <Foundation/Foundation.h>
#import <CoreVideo/CoreVideo.h>

/// Render a 4x4 opaque color. Inputs and gains are in encoded sRGB.
/// BGRA stores sRGB bytes; 420v stores video-range BT.709 Y'CbCr.
/// tagBT709 controls metadata, not those bytes. NO leaves no attachments;
/// callers may then attach their own tags. Release the result with
/// CVPixelBufferRelease. Returns NULL on failure or unsupported format.
FOUNDATION_EXPORT CVPixelBufferRef CPARenderGain(float r, float g, float b,
                                                float gainR, float gainG, float gainB,
                                                OSType format, BOOL tagBT709)
    CF_RETURNS_RETAINED;

/// Decode the center pixel to sRGB [0,1] using the buffer's current tags.
/// With no tags, assume the encoding used by CPARenderGain for that format.
/// On failure, returns NO and does not write to outRGB.
FOUNDATION_EXPORT BOOL CPASampleCenter(CVPixelBufferRef buf, float outRGB[3]);

#endif
