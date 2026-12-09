// VCamColorPicker.h -- On-screen colour picker for the virtual camera
//
// A 60x60 hollow ring that sits above everything SpringBoard draws, with an
// 18pt invisible margin on each side so it can actually be grabbed on a moving
// preview. Its centre hole is the sample window: whatever is underneath it is
// read, averaged over a 6x6 block, and published into shared memory for the
// camera daemon to tint with. Off by default (kVCamPrefTintEnabled), toggled from the HUD or the app.
//
// The screen capture is the dangerous part. It runs on the main thread only,
// crops 6x6 before rasterising, and hands every +1 object to ARC or releases it,
// because a leaked full-screen IOSurface at 15 Hz is how SpringBoard gets killed.

#pragma once
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface VCamColorPicker : NSObject

+ (instancetype)shared;

/// Re-read the configuration and show or hide the ring accordingly. Called at
/// SpringBoard bootstrap and on every config-changed notification.
- (void)refresh;

/// YES once the overlay window exists.
@property (nonatomic, readonly) BOOL isPresented;

/// Last sampled colour, for the app's preview swatch.
@property (nonatomic, readonly) UIColor *sampledColor;

@end

NS_ASSUME_NONNULL_END
