#import <objc/runtime.h>
#import "StrataGuestControls.h"
#import "LCSharedUtils.h"
#import "utils.h"
#import <UIKit/UIKit.h>
#import <ImageIO/ImageIO.h>
#import <unistd.h>
#import <stdlib.h>
#import <string.h>
#import <math.h>
#import <mach/mach.h>
#import <os/proc.h>
@import GameController;
@import AVFoundation;
#import "StrataNxBuiltinSkin.h"

// Optional NxNative appearance-only bezel. This is a transparent touch-through
// decoration that lives between the Metal picture and the original gamepad.
// It never resizes the picture, creates touch controls or changes guest input.

/* White plastic handheld artwork, modelled on the supplied portrait skin.
   These are cosmetic shapes only: DmGamepad remains responsible for ALL input. */
static void StrataNxDrawBevel(CGRect frame, CGFloat radius, NSString *label, CGFloat font) {
    UIBezierPath *shape = [UIBezierPath bezierPathWithRoundedRect:frame cornerRadius:radius];
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSaveGState(ctx);
    CGContextSetShadowWithColor(ctx, CGSizeMake(0, 2.3), 3, UIColor.blackColor.CGColor);
    [[UIColor colorWithWhite:0.95 alpha:1] setFill];
    [shape fill];
    CGContextRestoreGState(ctx);
    shape.lineWidth = 1.7;
    [[UIColor colorWithWhite:0.14 alpha:1] setStroke];
    [shape stroke];
    UIBezierPath *lip = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(frame, 2.5, 2.5)
                                                  cornerRadius:MAX(1, radius - 2.5)];
    lip.lineWidth = 1;
    [[UIColor colorWithWhite:1 alpha:0.9] setStroke]; [lip stroke];
    if (label.length) {
        NSDictionary *attrs = @{
            NSFontAttributeName: [UIFont systemFontOfSize:font weight:UIFontWeightMedium],
            NSForegroundColorAttributeName: [UIColor colorWithWhite:0.36 alpha:1]
        };
        CGSize text = [label sizeWithAttributes:attrs];
        CGRect pos = CGRectMake(CGRectGetMidX(frame) - text.width/2,
                                CGRectGetMidY(frame) - text.height/2,
                                text.width, text.height);
        [label drawInRect:pos withAttributes:attrs];
    }
}
static void StrataNxDrawAnalog(CGPoint c, CGFloat radius) {
    CGRect outside = CGRectMake(c.x-radius,c.y-radius,radius*2,radius*2);
    UIBezierPath *ring = [UIBezierPath bezierPathWithOvalInRect:outside];
    [[UIColor colorWithWhite:0.12 alpha:1] setFill]; [ring fill];
    UIBezierPath *inside = [UIBezierPath bezierPathWithOvalInRect:CGRectInset(outside, 4, 4)];
    [[UIColor colorWithWhite:0.94 alpha:1] setFill]; [inside fill];
    inside.lineWidth = 2.0; [[UIColor colorWithWhite:0.58 alpha:1] setStroke]; [inside stroke];
    UIBezierPath *thumb = [UIBezierPath bezierPathWithOvalInRect:CGRectInset(outside,radius*0.28,radius*0.28)];
    [[UIColor colorWithWhite:0.88 alpha:1] setFill]; [thumb fill];
    thumb.lineWidth = 1.0; [[UIColor colorWithWhite:0.67 alpha:1] setStroke]; [thumb stroke];
}
static void StrataNxDrawDPad(CGPoint c, CGFloat unit) {
    CGFloat a=unit*0.36, b=unit;
    UIBezierPath *p=[UIBezierPath bezierPath];
    [p moveToPoint:CGPointMake(c.x-a,c.y-b)];
    [p addLineToPoint:CGPointMake(c.x+a,c.y-b)];
    [p addLineToPoint:CGPointMake(c.x+a,c.y-a)];
    [p addLineToPoint:CGPointMake(c.x+b,c.y-a)];
    [p addLineToPoint:CGPointMake(c.x+b,c.y+a)];
    [p addLineToPoint:CGPointMake(c.x+a,c.y+a)];
    [p addLineToPoint:CGPointMake(c.x+a,c.y+b)];
    [p addLineToPoint:CGPointMake(c.x-a,c.y+b)];
    [p addLineToPoint:CGPointMake(c.x-a,c.y+a)];
    [p addLineToPoint:CGPointMake(c.x-b,c.y+a)];
    [p addLineToPoint:CGPointMake(c.x-b,c.y-a)];
    [p addLineToPoint:CGPointMake(c.x-a,c.y-a)];
    [p closePath];
    CGContextRef ctx=UIGraphicsGetCurrentContext();
    CGContextSaveGState(ctx);
    CGContextSetShadowWithColor(ctx,CGSizeMake(0,2),3,[UIColor colorWithWhite:0.1 alpha:0.5].CGColor);
    [[UIColor colorWithWhite:0.95 alpha:1] setFill]; [p fill];
    CGContextRestoreGState(ctx);
    p.lineWidth=2; [[UIColor colorWithWhite:0.13 alpha:1] setStroke]; [p stroke];
    [[UIColor colorWithWhite:0.52 alpha:1] setStroke];
    for (NSInteger i=0;i<4;i++) {
        CGFloat ang=M_PI_2*i;
        CGFloat dx=cos(ang),dy=sin(ang);
        UIBezierPath *notch=[UIBezierPath bezierPath];
        [notch moveToPoint:CGPointMake(c.x+dx*unit*0.65-dy*unit*0.11,c.y+dy*unit*0.65+dx*unit*0.11)];
        [notch addLineToPoint:CGPointMake(c.x+dx*unit*0.65+dy*unit*0.11,c.y+dy*unit*0.65-dx*unit*0.11)];
        notch.lineWidth=1.5; [notch stroke];
    }
}
static void StrataNxDrawPortraitHandheld(CGRect bounds, CGRect game) {
    // Bounds remain those of NxNative's native controller/screen layout.
    // The GameView is excluded by the caller's even/odd clipping path.
    CGFloat w=bounds.size.width, h=bounds.size.height;
    CGFloat bottom=CGRectGetMaxY(game);
    CGFloat remaining=MAX(180,h-bottom);
    CGFloat unit=w/923.0;
    // Display edge just outside the unmodified native picture viewport.
    CGRect bezel=CGRectInset(game, -MAX(2,8*unit), -MAX(2,8*unit));
    UIBezierPath *screen=[UIBezierPath bezierPathWithRoundedRect:bezel cornerRadius:13*unit];
    screen.lineWidth=MAX(2,8*unit);
    [[UIColor colorWithWhite:0.10 alpha:1] setStroke]; [screen stroke];
    UIBezierPath *rim=[UIBezierPath bezierPathWithRoundedRect:CGRectInset(bezel,-3*unit,-3*unit)
                                                 cornerRadius:16*unit];
    rim.lineWidth=MAX(1,3*unit);
    [[UIColor colorWithWhite:1 alpha:1] setStroke]; [rim stroke];

    // Place the photographic controls in the unused portrait panel.
    // Decorative only: the real transparent DmGamepad remains ABOVE this view.
    CGFloat shouldersY=bottom+remaining*0.14;
    CGFloat shoulderH=MAX(19,42*unit);
    CGFloat gap=4*unit;
    StrataNxDrawBevel(CGRectMake(w*0.045,shouldersY,w*0.16,shoulderH),10*unit,@"L",MAX(13,18*unit));
    StrataNxDrawBevel(CGRectMake(w*0.045+w*0.16+gap,shouldersY,w*0.16,shoulderH),10*unit,@"ZL",MAX(12,15*unit));
    StrataNxDrawBevel(CGRectMake(w*0.63,shouldersY,w*0.16,shoulderH),10*unit,@"ZR",MAX(12,15*unit));
    StrataNxDrawBevel(CGRectMake(w*0.63+w*0.16+gap,shouldersY,w*0.16,shoulderH),10*unit,@"R",MAX(13,18*unit));

    // Centre speaker perforations echo the reference image.
    [[UIColor colorWithWhite:0.36 alpha:0.85] setFill];
    for (int row=0;row<3;row++) for (int col=0;col<6;col++) {
        CGFloat d=4*unit;
        CGFloat x=w*0.415+col*30*unit, y=shouldersY+shoulderH*0.29+row*12*unit;
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(x,y,d,d)] fill];
    }

    CGFloat controlsY=bottom+remaining*0.45;
    CGFloat dpadUnit=MIN(w*0.145,remaining*0.15);
    StrataNxDrawDPad(CGPointMake(w*0.25,controlsY),dpadUnit);
    CGFloat keyRadius=MIN(w*0.078,remaining*0.086);
    StrataNxDrawBevel(CGRectMake(w*0.75-keyRadius,controlsY-dpadUnit*0.94-keyRadius,
                               2*keyRadius,2*keyRadius),keyRadius,@"X",MAX(16,22*unit));
    StrataNxDrawBevel(CGRectMake(w*0.75-keyRadius*2.05-keyRadius,controlsY-keyRadius,
                               2*keyRadius,2*keyRadius),keyRadius,@"Y",MAX(16,22*unit));
    StrataNxDrawBevel(CGRectMake(w*0.75+keyRadius*2.05-keyRadius,controlsY-keyRadius,
                               2*keyRadius,2*keyRadius),keyRadius,@"A",MAX(16,22*unit));
    StrataNxDrawBevel(CGRectMake(w*0.75-keyRadius,controlsY+dpadUnit*0.94-keyRadius,
                               2*keyRadius,2*keyRadius),keyRadius,@"B",MAX(16,22*unit));
    CGFloat analogRadius=MIN(w*0.115,remaining*0.115);
    CGFloat analogY=bottom+remaining*0.79;
    StrataNxDrawAnalog(CGPointMake(w*0.25,analogY),analogRadius);
    StrataNxDrawAnalog(CGPointMake(w*0.75,analogY),analogRadius);
}

// Optional touch-coordinate bridge for the imported white-shell artwork.
// UIKit still routes the real UITouch to the game's DmGamepad (not a fake pad).
// Only the location reported TO THAT SPECIFIC pad is translated. This leaves
// the original engine's multi-touch, haptics, drag ownership and HID handling
// responsible for the actual input; no game binary or C input hooks required.
static char StrataNxPadArtTouchEnabledKey;
static char LinkAwakeningGoldArtworkKey;
static char StrataNxTouchArtRoleKey;
static char ZNRealControllerHiddenKey;
static CGPoint (*StrataOriginalLocationInView)(id, SEL, UIView *) = NULL;

enum {
    StrataArtNoMapping = 0, StrataArtFace = 1, StrataArtDpad,
    StrataArtLeftStick, StrataArtRightStick, StrataArtL, StrataArtZL,
    StrataArtZR, StrataArtR, StrataArtMinus, StrataArtPlus
};

static BOOL StrataArtNear(CGPoint point, CGFloat x, CGFloat y, CGFloat rx, CGFloat ry) {
    CGFloat dx = (point.x - x) / rx, dy = (point.y - y) / ry;
    return dx * dx + dy * dy <= 1.0;
}

// These are the measured button centres in the user-supplied 923 x 2000 skin.
// Coordinates remain normalized so iPhone 15 resolution changes do not matter.
// Artwork pixel centres (not the guest's native button positions).
// Portrait 923x2000: measured from IMG_7621; landscape 1792x1008:
// measured from IMG_7623. Keep ALL remapping and artwork hit-tests tied
// to these exact centres so changes cannot drift between methods.
// The imported image still has its original A/B/X/Y diamond above the
// right look stick. Swap their artwork, THEN move input hit centres by the
// identical offset. The visual and actual controls must never diverge.
static CGPoint StrataArtOriginalFaceCentre(BOOL landscape, int b) {
    static const CGFloat portraitX[4] = {0.8743, 0.7469, 0.7482, 0.6169}; // A B X Y
    static const CGFloat portraitY[4] = {0.6459, 0.7041, 0.5817, 0.6459};
    static const CGFloat landscapeX[4] = {0.8856, 0.8401, 0.8401, 0.7945};
    static const CGFloat landscapeY[4] = {0.3613, 0.4411, 0.2804, 0.3613};
    b = MAX(0, MIN(b, 3));
    return CGPointMake(landscape ? landscapeX[b] : portraitX[b],
                       landscape ? landscapeY[b] : portraitY[b]);
}
static CGPoint StrataArtOriginalFaceGroupCentre(BOOL landscape) {
    return landscape ? CGPointMake(0.8401, 0.3613)
                     : CGPointMake(0.7466, 0.6449);
}
static CGPoint StrataArtOriginalRightStickCentre(BOOL landscape) {
    return landscape ? CGPointMake(0.8381, 0.6185)
                     : CGPointMake(0.7469, 0.8361);
}
static CGPoint StrataArtFaceCentre(BOOL landscape, int b) {
    // Preserve the original ABXY diamond in the supplied landscape artwork.
    return StrataArtOriginalFaceCentre(landscape, b);
}
static CGPoint StrataArtDpadCentre(BOOL landscape) {
    return landscape ? CGPointMake(0.1590, 0.6161) : CGPointMake(0.2490, 0.6460);
}
static CGPoint StrataArtStickCentre(BOOL landscape, BOOL right) {
    if (right) return StrataArtOriginalRightStickCentre(landscape);
    return landscape ? CGPointMake(0.1590, 0.3620)
                     : CGPointMake(0.2438, 0.8379);
}
static CGPoint StrataArtGearCentre(BOOL landscape) {
    return landscape ? CGPointMake(0.4999, 0.7982) : CGPointMake(0.4999, 0.9363);
}
static NSInteger StrataNxArtRole(CGPoint p, BOOL landscape) {
    if (!isfinite(p.x) || !isfinite(p.y)) return StrataArtNoMapping;
    if (landscape) {
        if (StrataArtNear(p, 0.1318, 0.1827, 0.026, 0.025)) return StrataArtL;
        if (StrataArtNear(p, 0.2038, 0.1827, 0.026, 0.025)) return StrataArtZL;
        if (StrataArtNear(p, 0.8006, 0.1827, 0.026, 0.025)) return StrataArtR;
        if (StrataArtNear(p, 0.8757, 0.1827, 0.026, 0.025)) return StrataArtZR;
        if (StrataArtNear(p, 0.4122, 0.7982, 0.025, 0.038)) return StrataArtMinus;
        if (StrataArtNear(p, 0.5869, 0.7994, 0.025, 0.038)) return StrataArtPlus;
    } else {
        if (StrataArtNear(p, 0.119, 0.504, 0.081, 0.024)) return StrataArtL;
        if (StrataArtNear(p, 0.283, 0.504, 0.081, 0.024)) return StrataArtZL;
        if (StrataArtNear(p, 0.719, 0.504, 0.081, 0.024)) return StrataArtR;
        if (StrataArtNear(p, 0.879, 0.504, 0.081, 0.024)) return StrataArtZR;
        if (StrataArtNear(p, 0.3452, 0.9357, 0.058, 0.035)) return StrataArtMinus;
        if (StrataArtNear(p, 0.6559, 0.9339, 0.058, 0.035)) return StrataArtPlus;
    }
    for (int b = 0; b < 4; b++) {
        CGPoint f = StrataArtFaceCentre(landscape, b);
        if (StrataArtNear(p, f.x, f.y, landscape ? 0.029 : 0.068,
                        landscape ? 0.048 : 0.033)) return StrataArtFace;
    }
    CGPoint d = StrataArtDpadCentre(landscape);
    if (StrataArtNear(p, d.x, d.y, landscape ? 0.061 : 0.180,
                      landscape ? 0.106 : 0.097)) return StrataArtDpad;
    for (int i = 0; i < 2; i++) {
        CGPoint s = StrataArtStickCentre(landscape, i == 1);
        if (StrataArtNear(p, s.x, s.y, landscape ? 0.049 : 0.143,
                          landscape ? 0.090 : 0.069))
            return i ? StrataArtRightStick : StrataArtLeftStick;
    }
    return StrataArtNoMapping;
}

static CGPoint StrataArtNativePoint(id pad, SEL sel) {
    if (![pad respondsToSelector:sel]) return CGPointMake(NAN, NAN);
    CGPoint (*imp)(id, SEL) = (void *)[pad methodForSelector:sel];
    return imp(pad, sel);
}
static CGPoint StrataArtNativeButton(id pad, SEL sel, int b) {
    if (![pad respondsToSelector:sel]) return CGPointMake(NAN, NAN);
    CGPoint (*imp)(id, SEL, int) = (void *)[pad methodForSelector:sel];
    return imp(pad, sel, b);
}
static CGRect StrataArtNativePill(id pad, int b) {
    SEL sel = @selector(pillRect:);
    if (![pad respondsToSelector:sel]) return CGRectNull;
    CGRect (*imp)(id, SEL, int) = (void *)[pad methodForSelector:sel];
    return imp(pad, sel, b);
}
static CGFloat StrataArtNativeRadius(id pad, int index) {
    SEL sel = @selector(stickR:);
    if (![pad respondsToSelector:sel]) return 0;
    CGFloat (*imp)(id, SEL, int) = (void *)[pad methodForSelector:sel];
    return imp(pad, sel, index);
}

// One reference layout for ALL landscape skins. The reference screenshot
// is 1803x832: side panels ~21.4% each, game ~54% wide and ~66% high.
// The affine artwork frame also maps the old normalized native touch targets.
static CGRect ZNLandscapeReferenceFrame(CGRect bounds) {
    CGFloat w=bounds.size.width*1.12, h=bounds.size.height*1.365;
    return CGRectMake(CGRectGetMidX(bounds)-w*.5, CGRectGetMinY(bounds)-bounds.size.height*.183, w,h);
}
static CGRect ZNLandscapeReferenceDisplay(CGRect bounds) {
    CGFloat w=MIN(bounds.size.width*.54,bounds.size.height*.66*16.0/9.0);
    CGFloat h=w*9.0/16.0;
    return CGRectMake(CGRectGetMidX(bounds)-w*.5,CGRectGetMinY(bounds)+bounds.size.height*.435-h*.5,w,h);
}
static CGRect StrataNxArtworkFrame(CGRect bounds, UIImage *image) {
    if (!image || image.size.width <= 0 || image.size.height <= 0 ||
        bounds.size.width <= 0 || bounds.size.height <= 0) return bounds;
    // Portrait: fit the whole handheld; landscape: cover every screen pixel.
    // On wide iPhones, the 1792x1008 art is cropped centrally at the top
    // and bottom (never stretched). The same frame is used by rendering,
    // the game aperture, input hit-testing and skin touch remapping.
    BOOL landscapeArtwork = image.size.width > image.size.height;
    if (landscapeArtwork && bounds.size.width>bounds.size.height)
        return ZNLandscapeReferenceFrame(bounds);
    CGFloat sx = bounds.size.width / image.size.width;
    CGFloat sy = bounds.size.height / image.size.height;
    // Crop only the source image's outer black gutter in landscape. All
    // screen-aperture and touch positions use this SAME transformed frame.
    // Legacy JPEG artwork needs gutter crop. Built-in vectors have no
    // baked black gutters, so aspect-fill alone reaches every display edge
    // without cropping the shoulder buttons.
    BOOL usesPhotoFraming = !StrataNxIsBuiltinImage(image);
#if __has_include("StrataNxPhotoData.h")
    // Preserve the landscape crop used by the original photo-based themes.
    usesPhotoFraming |= StrataNxIsThemeImage(image);
#endif
    CGFloat scale = landscapeArtwork ? MAX(sx, sy) * (usesPhotoFraming ? 1.12 : 1.0) : MIN(sx, sy);
    CGSize fit = CGSizeMake(image.size.width*scale, image.size.height*scale);
    return CGRectMake(CGRectGetMidX(bounds)-fit.width/2,
                      CGRectGetMidY(bounds)-fit.height/2,fit.width,fit.height);
}
// Exact visible game opening cut out of the imported artwork. Shared by
// Metal-view layout and skin drawing: they MUST use the same rectangle.
static CGRect StrataNxArtworkAperture(CGRect bounds, UIImage *image) {
    if (!image || CGRectIsEmpty(bounds)) return CGRectNull;
    CGRect art = StrataNxArtworkFrame(bounds, image);
    BOOL portrait = bounds.size.height > bounds.size.width;
    CGRect hole = portrait
        ? CGRectMake(CGRectGetMinX(art) + art.size.width * (37.0/923.0),
                     CGRectGetMinY(art) + art.size.height * (138.0/2000.0),
                     art.size.width * (847.0/923.0),
                     art.size.height * (661.0/2000.0))
        : CGRectMake(CGRectGetMinX(art) + art.size.width * (463.0/1792.0),
                     CGRectGetMinY(art) + art.size.height * (169.0/1008.0),
                     art.size.width * (863.0/1792.0),
                     art.size.height * (574.0/1008.0));
    return CGRectIntersection(hole, bounds);
}

// NxNative Switch output is 16:9. Retain the ENTIRE picture (including HUD)
// inside the measured opening, using the maximum available width. Do not
// zoom/crop horizontally to fill a taller, non-16:9 controller photograph.
static CGRect StrataNxFullGameRect(CGRect aperture) {
    if (CGRectIsNull(aperture) || CGRectIsEmpty(aperture)) return CGRectNull;
    const CGFloat aspect = 16.0 / 9.0;
    CGFloat w = MIN(aperture.size.width, aperture.size.height * aspect);
    CGFloat h = w / aspect;
    return CGRectMake(CGRectGetMidX(aperture) - w * 0.5,
                      CGRectGetMidY(aperture) - h * 0.5, w, h);
}

// Replace the unused part of the original photo's tall black screen with
// the selected shell colour. No additional framebuffer, texture, image
// allocation or touch mapping change. Draw only outside the live image.
static void StrataNxPaintDisplaySurround(CGRect aperture, CGRect display, BOOL dark) {
    if (CGRectIsNull(aperture) || CGRectIsEmpty(aperture) ||
        CGRectIsNull(display) || CGRectIsEmpty(display)) return;
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;
    CGContextSaveGState(ctx);
    CGContextAddRect(ctx, aperture);
    CGContextAddRect(ctx, display);
    CGContextEOClip(ctx);
    CGContextSetFillColorWithColor(ctx, StrataNxBuiltShell(dark).CGColor);
    CGContextFillRect(ctx, aperture);
    CGContextRestoreGState(ctx);
}

// Display presets are fixed for a guest launch. No game-side texture or
// render-scale changes. Wide uses independent uniformly scaled photo panels
// so circular buttons stay circular and the centre can be much wider.
static char StrataNxWideSkinKey;
static char StrataNxFullScreenRootKey;
static char ZNNxEdgeToEdgeRootKey;
static char ZNNxEdgePadPreparedKey;
static NSString *ZNNxPendingEdgeGroup;
static UIInterfaceOrientationMask (*ZNNxOriginalOrientationMask)(id, SEL) = NULL;
static BOOL StrataNxIsWideSkin(UIView *skin) {
    return [objc_getAssociatedObject(skin,&StrataNxWideSkinKey) boolValue];
}
static NSString *StrataNxDisplayMode(NSUserDefaults *prefs) {
    NSString *mode=[prefs stringForKey:@"StrataNxDisplayLayout"];
    return [@[@"classic",@"wide",@"full"] containsObject:mode ?: @""] ? mode : @"wide";
}
typedef struct {
    CGRect display;
    CGRect leftFrame, rightFrame, footerFrame;
    CGRect leftSource, rightSource, footerSource;
} StrataNxWideGeometry;
static CGRect StrataNxImageFrameAt(CGSize size, CGFloat scale, CGPoint sourceCentre, CGPoint targetCentre) {
    return CGRectMake(targetCentre.x-sourceCentre.x*size.width*scale,
                      targetCentre.y-sourceCentre.y*size.height*scale,
                      size.width*scale,size.height*scale);
}
static CGRect StrataNxMapNormalizedRect(CGRect art, CGRect n) {
    return CGRectMake(art.origin.x+n.origin.x*art.size.width,
                      art.origin.y+n.origin.y*art.size.height,
                      n.size.width*art.size.width,n.size.height*art.size.height);
}
// Wide retains its larger 16:9 picture. The panel source is mapped to
// the entire side column, with the same affine transform for sprites/hits.
static CGRect ZNWideMapSourceToRect(CGRect source, CGRect dest) {
    CGFloat sx=dest.size.width/MAX(source.size.width,.001);
    CGFloat sy=dest.size.height/MAX(source.size.height,.001);
    return CGRectMake(dest.origin.x-source.origin.x*sx,dest.origin.y-source.origin.y*sy,sx,sy);
}
static StrataNxWideGeometry StrataNxWideLayout(CGRect bounds, UIImage *image) {
    StrataNxWideGeometry l={0};
    CGFloat w=bounds.size.width,h=bounds.size.height;
    l.leftSource=CGRectMake(.068,.135,.179,.620);
    l.rightSource=CGRectMake(.748,.135,.194,.620);
    l.footerSource=CGRectMake(.380,.748,.240,.112);
    CGFloat gw=MIN(w*.66,h*.82*16.0/9.0),gh=gw*9.0/16.0;
    l.display=CGRectMake(CGRectGetMidX(bounds)-gw*.5,
                         CGRectGetMinY(bounds)+h*.035,gw,gh);
    CGFloat side=(w-gw)*.5;
    l.leftFrame=ZNWideMapSourceToRect(l.leftSource,CGRectMake(bounds.origin.x,bounds.origin.y,side,h));
    l.rightFrame=ZNWideMapSourceToRect(l.rightSource,CGRectMake(CGRectGetMaxX(l.display),bounds.origin.y,side,h));
    // Reserve a narrow black HUD strip above the footer, leaving gear and
    // plus/minus in the remaining height. The live image is never resized.
    CGFloat footerTop=CGRectGetMaxY(l.display)+h*.045+2;
    CGFloat footerH=MAX(1,CGRectGetMaxY(bounds)-footerTop-3);
    CGFloat footerScale=MAX(.01,MIN(w*.40/(image.size.width*.240),footerH/(image.size.height*.112)));
    l.footerFrame=StrataNxImageFrameAt(image.size,footerScale,
        CGPointMake(CGRectGetMidX(l.footerSource),CGRectGetMidY(l.footerSource)),
        CGPointMake(CGRectGetMidX(bounds),footerTop+footerH*.5));
    return l;
}
static CGRect StrataNxDisplayRect(CGRect bounds, UIImage *image, BOOL wide) {
    if (bounds.size.width>bounds.size.height) return wide ? StrataNxWideLayout(bounds,image).display : ZNLandscapeReferenceDisplay(bounds);
    if (!wide) return StrataNxFullGameRect(StrataNxArtworkAperture(bounds,image));
    // Portrait: maximize horizontal width, preserve 16:9 and keep the
    // existing lower controls untouched. The thick photo bezel is omitted.
    CGFloat w=bounds.size.width;
    CGFloat h=w*9.0/16.0;
    return CGRectMake(CGRectGetMinX(bounds),CGRectGetMinY(bounds)+bounds.size.height*.065,w,h);
}
// Shared drawing and HUD geometry: only the unused space BELOW the 16:9
// picture, never inside the live drawable or over the footer buttons.
static CGRect ZNPerformanceBlackBar(CGRect bounds, UIImage *image, BOOL wide) {
    if (!image || CGRectIsEmpty(bounds)) return CGRectNull;
    BOOL land=bounds.size.width>bounds.size.height;
    if (!land && wide) return CGRectNull; // no reserved bezel in portrait Wide
    CGRect game=StrataNxDisplayRect(bounds,image,wide);
    CGRect aperture=StrataNxArtworkAperture(bounds,image);
    if (CGRectIsNull(game)||CGRectIsEmpty(game)) return CGRectNull;
    CGFloat top=CGRectGetMaxY(game);
    CGFloat bottom=CGRectIsNull(aperture)?top:CGRectGetMaxY(aperture);
    if (land && wide) {
        bottom=MIN(CGRectGetMaxY(bounds),top+bounds.size.height*.045);
    } else if (land) {
        bottom=MAX(bottom,top+bounds.size.height*.035);
        bottom=MIN(bottom,MIN(top+bounds.size.height*.075,CGRectGetMinY(bounds)+bounds.size.height*.84));
    }
    if (bottom<=top) return CGRectNull;
    return CGRectIntersection(bounds,CGRectMake(CGRectGetMinX(game),top,game.size.width,bottom-top));
}
static void ZNPaintPerformanceBlackBar(CGRect bounds, UIImage *image, BOOL wide) {
    CGRect bar=ZNPerformanceBlackBar(bounds,image,wide);
    if (!CGRectIsNull(bar)&&!CGRectIsEmpty(bar)) { [UIColor.blackColor setFill]; UIRectFill(bar); }
}
static int StrataNxPanelForRole(NSInteger role) {
    switch (role) {
        case StrataArtFace: case StrataArtRightStick: case StrataArtR: case StrataArtZR: return 1;
        case StrataArtDpad: case StrataArtLeftStick: case StrataArtL: case StrataArtZL: return -1;
        default: return 0;
    }
}
static CGRect StrataNxControlFrame(CGRect bounds, UIImage *image, BOOL wide, CGFloat normalizedX) {
    if (wide && bounds.size.width>bounds.size.height) {
        StrataNxWideGeometry l=StrataNxWideLayout(bounds,image);
        return normalizedX<.25?l.leftFrame:normalizedX>.745?l.rightFrame:l.footerFrame;
    }
    return StrataNxArtworkFrame(bounds,image);
}
static CGPoint StrataNxNormalizeControlPoint(CGRect bounds, UIImage *image, CGPoint point, BOOL wide, NSInteger role) {
    CGRect art=StrataNxArtworkFrame(bounds,image);
    CGRect region=CGRectNull;
    if (bounds.size.width>bounds.size.height) {
        if (role==StrataArtNoMapping && CGRectContainsPoint(StrataNxDisplayRect(bounds,image,wide),point))
            return CGPointMake(NAN,NAN);
        if (wide) {
            StrataNxWideGeometry l=StrataNxWideLayout(bounds,image);
            int panel=role!=StrataArtNoMapping?StrataNxPanelForRole(role):
                point.x<CGRectGetMinX(l.display)?-1:point.x>=CGRectGetMaxX(l.display)?1:0;
            art=panel<0?l.leftFrame:panel>0?l.rightFrame:l.footerFrame;
            region=panel<0?l.leftSource:panel>0?l.rightSource:l.footerSource;
        }
    }
    CGPoint p=CGPointMake((point.x-art.origin.x)/MAX(art.size.width,1),
                          (point.y-art.origin.y)/MAX(art.size.height,1));
    if (role==StrataArtNoMapping && !CGRectIsNull(region) && !CGRectContainsPoint(region,p))
        return CGPointMake(NAN,NAN);
    return p;
}
// Resolve once per orientation/profile; guest ID is the original NxNative bundle ID.
static NSDictionary *ZNCustomLayoutProfile(NSString *group, BOOL land, BOOL wide) {
    if (!group.length) return @{};
    NSData *data=[[[NSUserDefaults alloc] initWithSuiteName:group] dataForKey:@"ZNCustomControlLayoutsV1"];
    id decoded=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;
    if (![decoded isKindOfClass:NSDictionary.class]) return @{};
    NSString *base=[NSString stringWithFormat:@"%@.%@",land?@"landscape":@"portrait",wide?@"wide":@"classic"];
    id shared=decoded[base];
    NSString *game=NSUserDefaults.lcGuestAppId.lowercaseString;
    id specific=game.length?decoded[[NSString stringWithFormat:@"%@|%@",game,base]]:nil;
    NSMutableDictionary *result=[NSMutableDictionary dictionary];
    if ([shared isKindOfClass:NSDictionary.class]) [result addEntriesFromDictionary:shared];
    if ([specific isKindOfClass:NSDictionary.class]) [result addEntriesFromDictionary:specific];
    return result;
}
static char ZNCustomProfileKey;
static char ZNCustomProfileModeKey;
static NSDictionary *ZNCustomProfileForSkin(UIView *skin) {
    BOOL land=skin.bounds.size.width>skin.bounds.size.height, wide=StrataNxIsWideSkin(skin);
    NSString *mode=[NSString stringWithFormat:@"%d.%d",land,wide];
    NSDictionary *profile=objc_getAssociatedObject(skin,&ZNCustomProfileKey);
    if (!profile || ![objc_getAssociatedObject(skin,&ZNCustomProfileModeKey) isEqual:mode]) {
        profile=ZNCustomLayoutProfile([skin valueForKey:@"sharedGroup"],land,wide);
        objc_setAssociatedObject(skin,&ZNCustomProfileKey,profile,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(skin,&ZNCustomProfileModeKey,mode,OBJC_ASSOCIATION_COPY_NONATOMIC);
    }
    return profile;
}
static CGRect ZNCustomGameDisplay(UIView *skin, CGRect base) {
    id v=ZNCustomProfileForSkin(skin)[@"__display"];
    if (![v isKindOfClass:NSDictionary.class] || ![v[@"scale"] isKindOfClass:NSNumber.class] || ![v[@"x"] isKindOfClass:NSNumber.class] || ![v[@"y"] isKindOfClass:NSNumber.class]) return base;
    CGFloat scale=[v[@"scale"] doubleValue],x=[v[@"x"] doubleValue],y=[v[@"y"] doubleValue];
    if (!isfinite(scale)||!isfinite(x)||!isfinite(y)) return base;
    scale=MAX(.65,MIN(1,scale)); x=MAX(0,MIN(1,x)); y=MAX(0,MIN(1,y));
    CGFloat w=base.size.width*scale,h=base.size.height*scale;
    return CGRectMake(base.origin.x+(base.size.width-w)*x,base.origin.y+(base.size.height-h)*y,w,h);
}
// Custom positions live in viewport-normalized coordinates. Only opt-in skins
// have this metadata; untouched layouts use the original input path.
static char ZNCustomLayoutHitsKey;

static CGPoint ZNCustomArtPoint(UIView *skin, CGPoint point, NSInteger role, BOOL *active) {
    NSArray<NSDictionary *> *hits = objc_getAssociatedObject(skin, &ZNCustomLayoutHitsKey);
    *active = hits.count > 0;
    if (!*active) return CGPointZero;
    NSDictionary *best = nil;
    CGFloat bestScore = CGFLOAT_MAX;
    for (NSDictionary *entry in hits) {
        NSInteger kind = [entry[@"role"] integerValue];
        if (role != StrataArtNoMapping && role != kind) continue;
        CALayer *layer = entry[@"layer"];
        if (layer.hidden) continue;
        CGFloat rx = MAX(1, layer.bounds.size.width * .5), ry = MAX(1, layer.bounds.size.height * .5);
        CGFloat dx = (point.x - layer.position.x)/rx, dy = (point.y - layer.position.y)/ry;
        CGFloat score = dx*dx + dy*dy;
        // A new touch must start within the visible sprite; a held touch may
        // travel outside its bounds to preserve stick motion and face drags.
        if (role == StrataArtNoMapping && (fabs(dx)>1 || fabs(dy)>1)) continue;
        if (score < bestScore) { bestScore=score; best=entry; }
    }
    if (!best) return CGPointMake(NAN,NAN);
    CGPoint centre = [best[@"centre"] CGPointValue];
    if (role == StrataArtNoMapping || (role != StrataArtDpad && role != StrataArtLeftStick && role != StrataArtRightStick)) return centre;
    CALayer *layer=best[@"layer"];
    BOOL land=skin.bounds.size.width>skin.bounds.size.height;
    CGFloat dx=(point.x-layer.position.x)/MAX(1,layer.bounds.size.width*.5);
    CGFloat dy=(point.y-layer.position.y)/MAX(1,layer.bounds.size.height*.5);
    CGFloat rx=role==StrataArtDpad?(land?.052:.145):(land?.040:.110);
    CGFloat ry=role==StrataArtDpad?(land?.086:.078):(land?.073:.055);
    return CGPointMake(centre.x+MAX(-1,MIN(1,dx))*rx,centre.y+MAX(-1,MIN(1,dy))*ry);
}

static NSInteger ZNCustomRoleAtPoint(UIView *skin, CGPoint point) {
    NSArray<NSDictionary *> *hits = objc_getAssociatedObject(skin, &ZNCustomLayoutHitsKey);
    NSDictionary *best = nil;
    CGFloat bestScore = CGFLOAT_MAX;
    for (NSDictionary *entry in hits) {
        CALayer *layer = entry[@"layer"];
        if (layer.hidden || layer.opacity < 0.2) continue;
        CGFloat rx = MAX(1, layer.bounds.size.width * .5);
        CGFloat ry = MAX(1, layer.bounds.size.height * .5);
        CGFloat dx = (point.x - layer.position.x) / rx;
        CGFloat dy = (point.y - layer.position.y) / ry;
        if (fabs(dx) > 1 || fabs(dy) > 1) continue;
        CGFloat score = dx*dx + dy*dy;
        if (score < bestScore) { bestScore = score; best = entry; }
    }
    return best ? [best[@"role"] integerValue] : StrataArtNoMapping;
}
static NSInteger ZNCustomFaceIndexAtPoint(UIView *skin, CGPoint point) {
    NSArray<NSDictionary *> *hits = objc_getAssociatedObject(skin, &ZNCustomLayoutHitsKey);
    NSInteger bestIndex = -1;
    CGFloat bestScore = CGFLOAT_MAX;
    for (NSDictionary *entry in hits) {
        NSString *key = entry[@"key"];
        if (![key hasPrefix:@"face"]) continue;
        CGPoint centre = [entry[@"centre"] CGPointValue];
        CGFloat dx = point.x-centre.x, dy = point.y-centre.y;
        CGFloat score = dx*dx+dy*dy;
        if (score < bestScore) { bestScore=score; bestIndex=[[key substringFromIndex:4] integerValue]; }
    }
    return bestIndex;
}

static CGPoint StrataNxArtPointInPad(UIView *pad, UIImage *image, CGPoint point, NSInteger role) {
    UIView *skin=[pad.superview viewWithTag:877144];
    if (!skin) return StrataNxNormalizeControlPoint(pad.bounds,image,point,NO,role);
    CGPoint local = [skin convertPoint:point fromView:pad];
    BOOL customActive = NO;
    CGPoint custom = ZNCustomArtPoint(skin,local,role,&customActive);
    if (customActive) return custom;
    return StrataNxNormalizeControlPoint(skin.bounds,image,local,
                                         StrataNxIsWideSkin(skin),role);
}
static CGRect StrataNxArtworkFrameInPad(UIView *pad, UIImage *image) {
    UIView *skin=[pad.superview viewWithTag:877144];
    if (!skin) return StrataNxArtworkFrame(pad.bounds,image);
    // This helper is used by the gear, which always lives in the footer.
    CGRect frame=StrataNxControlFrame(skin.bounds,image,StrataNxIsWideSkin(skin),.5);
    return [pad convertRect:frame fromView:skin];
}

static CGPoint StrataNxRemappedTouchLocation(id touch, SEL command, UIView *view) {
    CGPoint original = StrataOriginalLocationInView(touch, command, view);
    // Absolutely no touch mapping outside an explicitly opted-in NxNative pad.
    if (!view || ![NSStringFromClass(view.class) isEqualToString:@"DmGamepad"] ||
        !objc_getAssociatedObject(view, &StrataNxPadArtTouchEnabledKey) ||
        view.bounds.size.width <= 0 || view.bounds.size.height <= 0)
        return original;
    BOOL landscape = view.bounds.size.width > view.bounds.size.height;
    UIView *art = [view.superview viewWithTag:877144];
    id activeImage = [art valueForKey:landscape ? @"landscapeArtwork" : @"portraitArtwork"];
    if (!activeImage) return original;
    NSNumber *selected = objc_getAssociatedObject(touch, &StrataNxTouchArtRoleKey);
    NSInteger role = selected ? selected.integerValue : StrataArtNoMapping;
    CGPoint p=StrataNxArtPointInPad(view,(UIImage *)activeImage,original,role);
    if (!selected) {
        if (((UITouch *)touch).phase != UITouchPhaseBegan) return original;
        role = ZNCustomRoleAtPoint(art, [art convertPoint:original fromView:view]);
        if (role == StrataArtNoMapping) role = StrataNxArtRole(p, landscape);
        objc_setAssociatedObject(touch, &StrataNxTouchArtRoleKey,
                                @(role), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (role == StrataArtNoMapping) return original;

    // Source NxNative DmGamepad.m button identifiers. These are only used
    // to ask DmGamepad for its OWN current interactive target centres.
    // A B X Y L3 R3 L R ZL ZR + -
    switch (role) {
        case StrataArtL:
        case StrataArtZL:
        case StrataArtZR:
        case StrataArtR: {
            int button = role == StrataArtL ? 6 : role == StrataArtZL ? 8 :
                         role == StrataArtZR ? 9 : 7;
            CGPoint c = StrataArtNativeButton(view, @selector(dropCenter:), button);
            return (isfinite(c.x) && isfinite(c.y)) ? c : original;
        }
        case StrataArtMinus: {
            CGRect r = StrataArtNativePill(view, 11);
            return CGRectIsNull(r) ? original : CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r));
        }
        case StrataArtPlus: {
            CGRect r = StrataArtNativePill(view, 10);
            return CGRectIsNull(r) ? original : CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r));
        }
        case StrataArtFace: {
            // Preserve each A/B/X/Y identity after the visible sprites move.
            int closest = (int)ZNCustomFaceIndexAtPoint(art, p);
            if (closest < 0) {
                closest = 0; CGFloat best = CGFLOAT_MAX;
                for (int i = 0; i < 4; i++) {
                    CGPoint f = StrataArtFaceCentre(landscape, i);
                    CGFloat dx = (p.x - f.x) / (landscape ? 0.029 : 0.068);
                    CGFloat dy = (p.y - f.y) / (landscape ? 0.048 : 0.033);
                    CGFloat score = dx * dx + dy * dy;
                    if (score < best) { best = score; closest = i; }
                }
            }
            CGPoint pos = StrataArtNativeButton(view, @selector(facePos:), closest);
            return (isfinite(pos.x) && isfinite(pos.y)) ? pos : original;
        }
        case StrataArtDpad: {
            NSString *theme = nil;
            @try { theme = [art valueForKey:@"themeIdentifier"]; } @catch (__unused NSException *e) {}
            NSString *gameID = NSUserDefaults.lcGuestAppId.lowercaseString ?: @"";
            if ([theme isEqualToString:@"link-awakening-gold"] && [gameID containsString:@"01006bb00c6f0000"]) {
                CGPoint c = StrataArtNativePoint(view, @selector(stickHome));
                CGFloat radius = StrataArtNativeRadius(view, 0);
                if (!isfinite(c.x) || radius <= 0) return original;
                CGPoint d = StrataArtDpadCentre(landscape);
                CGFloat dx = fmax(-1, fmin(1, (p.x-d.x)/(landscape ? 0.052 : 0.145)));
                CGFloat dy = fmax(-1, fmin(1, (p.y-d.y)/(landscape ? 0.086 : 0.078)));
                return CGPointMake(c.x + dx*radius*0.85, c.y + dy*radius*0.85);
            }
            CGPoint c = StrataArtNativePoint(view, @selector(dpadCenter));
            // D-pad chooses direction continuously from the native touch point.
            CGFloat radius = 0;
            if ([view respondsToSelector:@selector(dpadR)]) {
                CGFloat (*imp)(id, SEL) = (void *)[view methodForSelector:@selector(dpadR)];
                radius = imp(view, @selector(dpadR));
            }
            if (!isfinite(c.x) || radius <= 0) return original;
            CGPoint d = StrataArtDpadCentre(landscape);
            CGFloat dx = fmax(-1, fmin(1, (p.x - d.x) / (landscape ? 0.052 : 0.145)));
            CGFloat dy = fmax(-1, fmin(1, (p.y - d.y) / (landscape ? 0.086 : 0.078)));
            return CGPointMake(c.x + dx * radius * 0.90, c.y + dy * radius * 0.90);
        }
        case StrataArtRightStick: {
            // NxNative's 3D right stick has no permanent visual hitbox.
            // At touch-down it claims a point in the controls' rightmost third,
            // provided that point is far from the native ABXY diamond.
            CGRect safe = CGRectNull;
            SEL safeSel = NSSelectorFromString(@"safe");
            if ([view respondsToSelector:safeSel]) {
                CGRect (*get)(id, SEL) = (void *)[view methodForSelector:safeSel];
                safe = get(view, safeSel);
            }
            if (CGRectIsNull(safe) || CGRectIsEmpty(safe)) safe = view.bounds;
            CGPoint home = CGPointMake(CGRectGetMaxX(safe)-MAX(8, safe.size.width*0.055),
                                       CGRectGetMinY(safe)+safe.size.height*0.52);
            CGFloat radius = StrataArtNativeRadius(view, 1);
            if (!isfinite(radius) || radius <= 0) return original;
            CGPoint s = StrataArtStickCentre(landscape, YES);
            CGFloat dx = fmax(-1, fmin(1, (p.x-s.x)/(landscape ? 0.040 : 0.110)));
            CGFloat dy = fmax(-1, fmin(1, (p.y-s.y)/(landscape ? 0.073 : 0.055)));
            return CGPointMake(home.x+dx*radius*0.82, home.y+dy*radius*0.82);
        }
        case StrataArtLeftStick: {
            CGPoint c = StrataArtNativePoint(view, @selector(stickHome));
            CGFloat radius = StrataArtNativeRadius(view, 0);
            if (!isfinite(c.x) || radius <= 0) return original;
            CGPoint s = StrataArtStickCentre(landscape, NO);
            CGFloat dx = fmax(-1, fmin(1, (p.x - s.x) / (landscape ? 0.040 : 0.110)));
            CGFloat dy = fmax(-1, fmin(1, (p.y - s.y) / (landscape ? 0.073 : 0.055)));
            return CGPointMake(c.x + dx * radius * 0.85, c.y + dy * radius * 0.85);
        }
        default: return original;
    }
}

// Shared by the original and artwork gear buttons, independent of theme
// and the Real Controller Engine's animation/haptic/sound preferences.
static void ZNConfirmReturnHome(UIControl *gear);
@interface ZNGearHomeGesture : UILongPressGestureRecognizer <UIGestureRecognizerDelegate>
- (void)held:(UILongPressGestureRecognizer *)gesture;
@end
@implementation ZNGearHomeGesture
- (void)held:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state==UIGestureRecognizerStateBegan && [self.view isKindOfClass:UIControl.class])
        ZNConfirmReturnHome((UIControl *)self.view);
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    // The native UIButton's context-menu long press must yield to this hold.
    // Ordinary short taps remain owned by the existing UIMenu.
    return other!=gesture && other.view==gesture.view;
}
@end
static char ZNGearHomeGestureKey;
static void ZNBindReturnHomeGesture(UIControl *gear) {
    if (!gear || objc_getAssociatedObject(gear,&ZNGearHomeGestureKey)) return;
    ZNGearHomeGesture *hold=[[ZNGearHomeGesture alloc] initWithTarget:nil action:NULL];
    [hold addTarget:hold action:@selector(held:)];
    hold.delegate=hold;
    hold.minimumPressDuration=.6;
    hold.allowableMovement=12;
    hold.numberOfTouchesRequired=1;
    hold.cancelsTouchesInView=YES;
    for (UIGestureRecognizer *existing in gear.gestureRecognizers)
        [existing requireGestureRecognizerToFail:hold];
    [gear addGestureRecognizer:hold];
    objc_setAssociatedObject(gear,&ZNGearHomeGestureKey,hold,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    gear.accessibilityHint=@"Tap for game settings. Touch and hold to return to Zn’s Library.";
}

@interface StrataNxArtMenuBridge : NSObject <UIGestureRecognizerDelegate>
@property(nonatomic, weak) UIView *pad;
@end
@implementation StrataNxArtMenuBridge
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldReceiveTouch:(UITouch *)touch {
    CGPoint p = StrataOriginalLocationInView
        ? StrataOriginalLocationInView(touch, @selector(locationInView:), self.pad)
        : [touch locationInView:self.pad];
    CGSize b = self.pad.bounds.size;
    if (b.width <= 0 || b.height <= 0) return NO;
    BOOL landscape = b.width > b.height;
    UIView *skin = [self.pad.superview viewWithTag:877144];
    UIImage *image = [skin valueForKey:landscape ? @"landscapeArtwork" : @"portraitArtwork"];
    if (!image) return NO;
    CGPoint normalized=StrataNxNormalizeControlPoint(skin.bounds,image,[skin convertPoint:p fromView:self.pad],StrataNxIsWideSkin(skin),StrataArtNoMapping);
    CGPoint gear = StrataArtGearCentre(landscape);
    return StrataArtNear(normalized, gear.x, gear.y,
                         landscape ? 0.030 : 0.052,
                         landscape ? 0.042 : 0.035);
}
- (void)openMenu:(UITapGestureRecognizer *)tap {
    if (tap.state != UIGestureRecognizerStateRecognized) return;
    for (UIView *v in self.pad.subviews) {
        if ([NSStringFromClass(v.class) isEqualToString:@"DmMenuButton"] &&
            [v isKindOfClass:UIControl.class]) {
            [(UIControl *)v sendActionsForControlEvents:UIControlEventTouchUpInside];
            return;
        }
    }
}
@end

// Visual feedback observes only touch events that NxNative already handles.
// Its input methods still execute unchanged, including cancellation and drag.
// NxNative paints its buttons in _controls, but its full-screen DmGamepad UIView
// STILL hit-tests the invisible native controls. Only accept touches inside
// imported artwork buttons; keep the engine to own those touches and publish HID.
static UIView *(*StrataOldNxPadHitTest)(id, SEL, CGPoint, UIEvent *) = NULL;
static UIView *StrataNxPadHitTest(id pad, SEL selector, CGPoint point, UIEvent *event) {
    UIView *hit = StrataOldNxPadHitTest
        ? StrataOldNxPadHitTest(pad, selector, point, event) : nil;
    UIView *view = (UIView *)pad;
    // In controller-only mode, reject the pad itself but preserve its menu subview.
    if ([objc_getAssociatedObject(pad, &ZNRealControllerHiddenKey) boolValue] && hit == view) return nil;
    if ((hit && hit != view) || !objc_getAssociatedObject(pad, &StrataNxPadArtTouchEnabledKey))
        return hit; // preserve the real artwork menu button and non-skin games
    if ([objc_getAssociatedObject(pad, &ZNRealControllerHiddenKey) boolValue]) return nil;
    if (!hit) {
        UIView *skin=[view.superview viewWithTag:877144];
        if (![objc_getAssociatedObject(skin,&ZNCustomLayoutHitsKey) count] || view.hidden ||
            view.alpha<=.01 || !view.userInteractionEnabled || !CGRectContainsPoint(view.bounds,point)) return nil;
    }
    BOOL landscape = view.bounds.size.width > view.bounds.size.height;
    UIView *skin = [view.superview viewWithTag:877144];
    UIImage *image = [skin valueForKey:landscape ? @"landscapeArtwork" : @"portraitArtwork"];
    if (!image) return hit; // no artwork for this orientation: native fallback
    CGPoint artPoint=StrataNxArtPointInPad(view,image,point,StrataArtNoMapping);
    // No mapping = NO input. In particular, no invisible native buttons
    // underneath the skin's game viewport or in the unused margins.
    NSInteger customRole = ZNCustomRoleAtPoint(skin, [skin convertPoint:point fromView:view]);
    if (customRole == StrataArtNoMapping && StrataNxArtRole(artPoint, landscape) == StrataArtNoMapping) return nil;
    return hit ?: view;
}
static void (*StrataOldNxTouchesBegan)(id, SEL, NSSet<UITouch *> *, UIEvent *);
static void (*StrataOldNxTouchesMoved)(id, SEL, NSSet<UITouch *> *, UIEvent *);
static void (*StrataOldNxTouchesEnded)(id, SEL, NSSet<UITouch *> *, UIEvent *);
static void (*StrataOldNxTouchesCancelled)(id, SEL, NSSet<UITouch *> *, UIEvent *);

// NxNative renders virtual keys into a dedicated CALayer, separate from the
// DmGamepad UIView that dispatches touch HID. Hide that artwork layer (not the
// UIView: the engine still owns skin button touches). StrataNxPadHitTest
// separately blocks the invisible native touch regions when artwork is active.
static void StrataNxKeepNativeInputButHideDrawing(UIView *pad) {
    if (!pad || ![NSStringFromClass(pad.class) isEqualToString:@"DmGamepad"]) return;
    UIView *art = [pad.superview viewWithTag:877144];
    if (!art) return;
    BOOL landscape = pad.bounds.size.width > pad.bounds.size.height;
    UIImage *image = [art valueForKey:landscape ? @"landscapeArtwork" : @"portraitArtwork"];
    CALayer *controls = nil;
    @try {
        id layer = [pad valueForKey:@"controls"]; // NxNative's private CALayer *_controls
        if ([layer isKindOfClass:CALayer.class]) controls = layer;
    } @catch (NSException *e) {
        NSLog(@"[Strata Skin] NxNative control-layer lookup failed: %@", e.reason);
    }
    if (!controls) return;  // safest fallback: use the original native controls.
    if (image) {
        // White skin needs D-pad + right stick. Enable the existing 3D handler
        // in memory only; do not change saved gamepad preferences or profiles.
        @try {
            BOOL full = [[pad valueForKey:@"full"] boolValue];
            BOOL tap = [[pad valueForKey:@"tap"] boolValue];
            if (!full || tap) {
                [pad setValue:@NO forKey:@"tap"];
                [pad setValue:@YES forKey:@"full"];
                SEL apply = NSSelectorFromString(@"applyLayout");
                if ([pad respondsToSelector:apply]) {
                    void (*call)(id, SEL) = (void *)[pad methodForSelector:apply];
                    call(pad, apply);
                }
                [pad setNeedsLayout];
                NSLog(@"[Strata Skin] enabled NxNative 3D touch layout in memory only");
            }
        } @catch (NSException *e) {
            NSLog(@"[Strata Skin] kept original input layout: %@", e.reason);
        }
    }
    BOOL physicalPad = NO;
    @try { physicalPad = [[pad valueForKey:@"padOff"] boolValue]; }
    @catch (__unused NSException *e) {}
    controls.hidden = image != nil || physicalPad;
    // The gear is a separate UIButton (outside _controls): remove its native
    // drawing but leave the real UIButton and its menu actions intact.
    UIView *menu = nil;
    for (UIView *child in pad.subviews)
        if ([NSStringFromClass(child.class) isEqualToString:@"DmMenuButton"]) {
            menu = child; break;
        }
    if (menu) {
        if (image) {
            // A UIButton's imageView can use more than one layer; hide all
            // native gear artwork, not its UIKit touch system.
            menu.layer.opacity = 0;
            menu.backgroundColor = UIColor.clearColor;
            menu.layer.borderWidth = 0;
            menu.layer.shadowOpacity = 0;
            menu.tintColor = UIColor.clearColor;
            menu.layer.sublayers.firstObject.opacity = 0;
        } else {
            menu.layer.opacity = 1;
            // Moving from an imported skin to an orientation without artwork
            // must restore the original native gear appearance and hit target.
            menu.backgroundColor = [UIColor colorWithWhite:1 alpha:0.14];
            menu.layer.borderWidth = 1.5;
            menu.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.38].CGColor;
            menu.layer.shadowOpacity = 0.2;
            menu.tintColor = [UIColor colorWithWhite:1 alpha:0.6];
            menu.layer.sublayers.firstObject.opacity = 1;
        }
    }
}

static void StrataNxSkinTouchVisual(id pad, NSSet<UITouch *> *touches, BOOL ending) {
    UIView *container = ((UIView *)pad).superview;
    UIView *skin = [container viewWithTag:877144];
    SEL selector = @selector(strataTrackTouches:ending:);
    if (!skin || ![skin respondsToSelector:selector]) return;
    void (*track)(id, SEL, NSSet<UITouch *> *, BOOL) = (void *)[skin methodForSelector:selector];
    track(skin, selector, touches, ending);
}
// Prime each touch's Skin role BEFORE NxNative's native touchesBegan gets
// its first locationInView:. UIKit can query a touch during hit testing,
// where UITouch.phase is not reliably "Began", so lazy selection was fragile.
static void StrataNxPrimeArtTouchRoles(UIView *pad, NSSet<UITouch *> *touches) {
    if (!pad || !objc_getAssociatedObject(pad, &StrataNxPadArtTouchEnabledKey)) return;
    UIView *art = [pad.superview viewWithTag:877144];
    BOOL landscape = pad.bounds.size.width > pad.bounds.size.height;
    UIImage *image = [art valueForKey:landscape ? @"landscapeArtwork" : @"portraitArtwork"];
    if (!image || !StrataOriginalLocationInView) return;
    for (UITouch *touch in touches) {
        CGPoint native = StrataOriginalLocationInView(touch, @selector(locationInView:), pad);
        CGPoint p=StrataNxArtPointInPad(pad,image,native,StrataArtNoMapping);
        NSInteger role = ZNCustomRoleAtPoint(art, [art convertPoint:native fromView:pad]);
        if (role == StrataArtNoMapping) role = StrataNxArtRole(p, landscape);
        objc_setAssociatedObject(touch, &StrataNxTouchArtRoleKey,
                                @(role), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        // No synchronous NSLog in the touch hot path: first-frame input
        // must not stall for console I/O on memory-constrained iPhones.
    }
}
static void StrataNxTouchBegan(id pad, SEL selector, NSSet<UITouch *> *touches, UIEvent *event) {
    // Prime touch mapping before the guest reads UITouch, then dispatch to
    // the original HID handler IMMEDIATELY. Artwork feedback comes after.
    // Do not repeat expensive KVC / applyLayout on every single tap.
    StrataNxPrimeArtTouchRoles((UIView *)pad, touches);
    if (StrataOldNxTouchesBegan) StrataOldNxTouchesBegan(pad, selector, touches, event);
    StrataNxSkinTouchVisual(pad, touches, NO);
}
static void StrataNxTouchMoved(id pad, SEL selector, NSSet<UITouch *> *touches, UIEvent *event) {
    // Motion input takes priority over visual tracking.
    if (StrataOldNxTouchesMoved) StrataOldNxTouchesMoved(pad, selector, touches, event);
    StrataNxSkinTouchVisual(pad, touches, NO);
}
static void StrataNxClearArtTouchRoles(NSSet<UITouch *> *touches) {
    for (UITouch *touch in touches)
        objc_setAssociatedObject(touch, &StrataNxTouchArtRoleKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void StrataNxTouchEnded(id pad, SEL selector, NSSet<UITouch *> *touches, UIEvent *event) {
    if (StrataOldNxTouchesEnded) StrataOldNxTouchesEnded(pad, selector, touches, event);
    StrataNxSkinTouchVisual(pad, touches, YES);
    StrataNxClearArtTouchRoles(touches);
}
static void StrataNxTouchCancelled(id pad, SEL selector, NSSet<UITouch *> *touches, UIEvent *event) {
    if (StrataOldNxTouchesCancelled) StrataOldNxTouchesCancelled(pad, selector, touches, event);
    StrataNxSkinTouchVisual(pad, touches, YES);
    StrataNxClearArtTouchRoles(touches);
}
static void StrataNxHookPadVisualEvents(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class padClass = NSClassFromString(@"DmGamepad");
        if (!padClass) return;
        const struct {
            SEL selector;
            IMP replacement;
            void (**original)(id, SEL, NSSet<UITouch *> *, UIEvent *);
        } swaps[] = {
            {@selector(touchesBegan:withEvent:), (IMP)StrataNxTouchBegan, &StrataOldNxTouchesBegan},
            {@selector(touchesMoved:withEvent:), (IMP)StrataNxTouchMoved, &StrataOldNxTouchesMoved},
            {@selector(touchesEnded:withEvent:), (IMP)StrataNxTouchEnded, &StrataOldNxTouchesEnded},
            {@selector(touchesCancelled:withEvent:), (IMP)StrataNxTouchCancelled, &StrataOldNxTouchesCancelled}
        };
        for (NSUInteger i = 0; i < sizeof(swaps)/sizeof(swaps[0]); i++) {
            Method method = class_getInstanceMethod(padClass, swaps[i].selector);
            if (!method) continue;
            *swaps[i].original = (void *)method_getImplementation(method);
            method_setImplementation(method, swaps[i].replacement);
        }
        Method hit = class_getInstanceMethod(padClass, @selector(hitTest:withEvent:));
        if (hit) {
            StrataOldNxPadHitTest = (void *)method_getImplementation(hit);
            method_setImplementation(hit, (IMP)StrataNxPadHitTest);
        }
    });
}

static void StrataEnableNxSkinTouchMapping(UIView *pad) {
    if (!pad || objc_getAssociatedObject(pad, &StrataNxPadArtTouchEnabledKey)) return;
    SEL sel = @selector(locationInView:);
    if (!StrataOriginalLocationInView) {
        Method method = class_getInstanceMethod(UITouch.class, sel);
        if (!method) return;
        StrataOriginalLocationInView = (void *)method_getImplementation(method);
        method_setImplementation(method, (IMP)StrataNxRemappedTouchLocation);
    }
    objc_setAssociatedObject(pad, &StrataNxPadArtTouchEnabledKey,
                            @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    StrataNxHookPadVisualEvents();
    // The actual native UIMenu is attached to a transparent UIButton at
    // the artwork's gear position by StrataNxUpdateGameMenuButton below.
    // A separate tap gesture calling TouchUpInside did not present the UIMenu.
    NSLog(@"[Strata] NxNative white art touch targets mapped to native DmGamepad");
}

static NSString * const StrataNxSkinStyleKey = @"StrataNxSkinStyle";
static BOOL StrataNxSkinIsEnabled(NSString *group) {
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:[LCSharedUtils appGroupID]];
    id saved = [defaults objectForKey:@"StrataNxSkinEnabled"];
    BOOL enabled = saved ? [saved boolValue] : YES;
    return group.length > 0 && enabled;
}
static const NSInteger StrataNxSkinViewTag = 877144;

static UIColor *StrataNxCustomThemeColor(NSString *identifier) {
    static NSDictionary<NSString *, NSArray<NSNumber *> *> *palette;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        palette = @{
            @"pearl": @[@0.88,@0.88,@0.88],
            @"amoled": @[@0.08,@0.08,@0.08],
            @"switch-neon": @[@0.08,@0.48,@0.62],
            @"switch-blue-red": @[@0.12,@0.30,@0.82],
            @"switch-pearl-photo": @[@0.88,@0.88,@0.88],
            @"zelda": @[@0.20,@0.53,@0.29], @"mario": @[@0.88,@0.16,@0.14],
            @"kirby": @[@0.95,@0.42,@0.67], @"luigi": @[@0.18,@0.55,@0.29],
            @"peach": @[@0.96,@0.57,@0.70], @"bowser": @[@0.82,@0.25,@0.12],
            @"zelda-classic-edition": @[@0.20,@0.53,@0.29],
            @"zelda-1": @[@0.83,@0.64,@0.18], @"adventure-of-link": @[@0.60,@0.25,@0.21],
            @"a-link-to-the-past": @[@0.28,@0.48,@0.25], @"links-awakening": @[@0.91,@0.54,@0.69], @"link-awakening-gold": @[@0.95,@0.67,@0.12],
            @"ocarina-of-time": @[@0.25,@0.48,@0.33], @"majoras-mask": @[@0.42,@0.31,@0.62],
            @"oracle-of-ages": @[@0.25,@0.49,@0.77], @"oracle-of-seasons": @[@0.78,@0.28,@0.20],
            @"wind-waker": @[@0.15,@0.61,@0.78], @"minish-cap": @[@0.29,@0.58,@0.30],
            @"twilight-princess": @[@0.34,@0.39,@0.51], @"phantom-hourglass": @[@0.19,@0.58,@0.75],
            @"spirit-tracks": @[@0.28,@0.48,@0.75], @"skyward-sword": @[@0.24,@0.51,@0.78],
            @"a-link-between-worlds": @[@0.75,@0.40,@0.54], @"triforce-heroes": @[@0.77,@0.47,@0.24],
            @"breath-of-the-wild": @[@0.24,@0.56,@0.72], @"tears-of-the-kingdom": @[@0.57,@0.52,@0.26],
            @"echoes-of-wisdom": @[@0.79,@0.47,@0.61]
        };
    });
    NSArray<NSNumber *> *rgb = identifier.length ? palette[identifier] : nil;
    if (rgb.count != 3) return nil;
    return [UIColor colorWithRed:rgb[0].doubleValue green:rgb[1].doubleValue
                            blue:rgb[2].doubleValue alpha:1];
}


@interface StrataNxThemeBundleToken : NSObject
@end
@implementation StrataNxThemeBundleToken
@end

#include "ZNThemeSignatures.h"
#include "ZNGameWorldArtwork.h"

static char ZNSwitchPearlPhotoKey;
static char ZNSwitchNeonPhotoKey;
static UIImage *StrataNxLoadThemeArtwork(NSString *identifier, BOOL portrait, BOOL thumbnail, BOOL lowMemory, BOOL controls) {
    BOOL neon=[identifier isEqualToString:@"switch-neon"];
    BOOL blueRed=[identifier isEqualToString:@"switch-blue-red"];
    BOOL pearl=[identifier isEqualToString:@"switch-pearl-photo"];
#if defined(STRATA_NX_SWITCH_PHOTOS)
    if (!portrait && (neon || pearl)) {
        UIImage *photo=[UIImage imageWithData:StrataNxPackedSwitchPhotoData(pearl,controls)];
        if (photo) {
            objc_setAssociatedObject(photo,&StrataNxPreparedPhotoKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(photo,&StrataNxThemeImageKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if (pearl) objc_setAssociatedObject(photo,&ZNSwitchPearlPhotoKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if (neon) objc_setAssociatedObject(photo,&ZNSwitchNeonPhotoKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return photo;
        }
    }
#endif
    if (pearl) {
        UIImage *photo=StrataNxBuiltinArtwork(portrait,NO,controls);
        return photo; // Keep the existing Pearl portrait/legacy fallback.
    }
    if (neon || blueRed) {
        CGSize size = portrait ? CGSizeMake(923,2000) : CGSizeMake(1792,1008);
        UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
        format.scale = thumbnail ? .32 : (lowMemory ? .75 : 1);
        format.opaque = YES;
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
        UIImage *plate = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
            [[UIColor colorWithWhite:.055 alpha:1] setFill];
            UIRectFill((CGRect){CGPointZero,size});
            CGRect left = portrait ? CGRectMake(0,size.height*.435,size.width*.49,size.height*.565) : CGRectMake(0,0,size.width*.255,size.height);
            CGRect right = portrait ? CGRectMake(size.width*.51,size.height*.435,size.width*.49,size.height*.565) : CGRectMake(size.width*.745,0,size.width*.255,size.height);
            StrataNxBuiltGradient([UIBezierPath bezierPathWithRoundedRect:left cornerRadius:44],
                                 blueRed ? [UIColor colorWithRed:.22 green:.48 blue:1 alpha:1] : [UIColor colorWithRed:0 green:.83 blue:.96 alpha:1],
                                 blueRed ? [UIColor colorWithRed:.08 green:.24 blue:.78 alpha:1] : [UIColor colorWithRed:0 green:.56 blue:.70 alpha:1]);
            StrataNxBuiltGradient([UIBezierPath bezierPathWithRoundedRect:right cornerRadius:44],
                                 [UIColor colorWithRed:1 green:.30 blue:.30 alpha:1],
                                 [UIColor colorWithRed:.78 green:.06 blue:.12 alpha:1]);
            StrataNxBuiltScreen(portrait ? CGRectMake(37,138,847,661) : CGRectMake(463,169,863,574), YES);
        }];
        UIImage *image = StrataNxBuildArtwork(portrait, YES, plate, format.scale, controls);
        if (image) {
            objc_setAssociatedObject(image,&StrataNxThemeImageKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(image,&ZNSwitchNeonPhotoKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return image;
    }
    NSArray<NSString *> *world=identifier.length?ZNGameWorldProfiles()[identifier]:nil;
    if ([identifier isEqualToString:@"link-awakening-gold"] && world.count==8) {
        CGFloat scale=thumbnail?.32:(lowMemory?.75:1.0);
        UIImage *image=StrataNxBuildArtworkWithDrawing(portrait,YES,nil,scale,controls,^(CGRect all){
            ZNDrawGameWorldPlate(world,portrait,all);
        });
        if(image){
            objc_setAssociatedObject(image,&StrataNxThemeImageKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(image,&ZNGameWorldArtworkKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if ([identifier isEqualToString:@"link-awakening-gold"])
                objc_setAssociatedObject(image,&LinkAwakeningGoldArtworkKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return image;
        }
    }
    if (!StrataNxCustomThemeColor(identifier)) return nil;
    @autoreleasepool {
        NSBundle *bundle = [NSBundle bundleForClass:StrataNxThemeBundleToken.class];
        NSString *name = [identifier stringByAppendingString:portrait ? @"-portrait" : @"-landscape"];
        NSURL *url = [bundle URLForResource:name withExtension:@"jpg" subdirectory:@"NxThemeArtwork"];
        if (!url) return nil;

        // ImageIO downsamples before allocating preview pixels. Gameplay keeps
        // the reference coordinates and renders only its active orientation.
        NSDictionary *sourceOptions = @{(__bridge NSString *)kCGImageSourceShouldCache: @NO};
        CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, (__bridge CFDictionaryRef)sourceOptions);
        if (!source) return nil;
        CGImageRef pixels;
        if (thumbnail || lowMemory) {
            NSDictionary *options = @{
                (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
                (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: (thumbnail ? @640 : @(portrait ? 1500 : 1344)),
                (__bridge NSString *)kCGImageSourceShouldCacheImmediately: @YES
            };
            pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
        } else {
            pixels = CGImageSourceCreateImageAtIndex(source, 0, NULL);
        }
        CFRelease(source);
        if (!pixels) return nil;
        UIImage *plate = [UIImage imageWithCGImage:pixels];
        CGImageRelease(pixels);
        // UIImage's logical size stays the same for geometry even when its bitmap
        // is downsampled. Draw the real keys over both representations.
        CGFloat scale = thumbnail ? 0.32 : (lowMemory ? 0.75 : 1.0);
        UIImage *image = StrataNxBuildArtwork(portrait, YES, plate, scale, controls);
        if (image) {
            objc_setAssociatedObject(image, &StrataNxThemeImageKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            // Mark supplied game-theme JPGs as complete shell artwork so the
            // landscape renderer displays the original frame, not a generic shell.
            objc_setAssociatedObject(image, &ZNGameWorldArtworkKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return image;
    }
}

// Press feedback uses the EXACT control geometry of the touch remapper,
// with no extra view hitboxes or replacement input handler.
static CGPoint StrataNxPressCentre(CGPoint p, NSInteger role, BOOL land) {
    switch (role) {
        case StrataArtFace: {
            CGFloat best=CGFLOAT_MAX; CGPoint point=CGPointZero;
            for (int i=0;i<4;i++) {
                CGPoint f=StrataArtFaceCentre(land,i);
                CGFloat dx=(p.x-f.x)/(land?0.029:0.068);
                CGFloat dy=(p.y-f.y)/(land?0.048:0.033);
                CGFloat score=dx*dx+dy*dy;
                if (score<best) { best=score;point=f; }
            }
            return point;
        }
        case StrataArtDpad: {
            CGPoint d=StrataArtDpadCentre(land);
            CGFloat dx=(p.x-d.x)/(land?0.052:0.145);
            CGFloat dy=(p.y-d.y)/(land?0.086:0.078);
            if (fabs(dx)>fabs(dy))
                d.x+=(dx>=0?1:-1)*(land?0.030:0.065);
            else
                d.y+=(dy>=0?1:-1)*(land?0.050:0.046);
            return d;
        }
        case StrataArtLeftStick: case StrataArtRightStick: {
            CGPoint s=StrataArtStickCentre(land,role==StrataArtRightStick);
            CGFloat dx=MAX(-1,MIN(1,(p.x-s.x)/(land?0.040:0.110)));
            CGFloat dy=MAX(-1,MIN(1,(p.y-s.y)/(land?0.073:0.055)));
            s.x+=dx*(land?0.012:0.026);
            s.y+=dy*(land?0.020:0.018);
            return s;
        }
        case StrataArtL: return land?CGPointMake(0.1318,0.1827):CGPointMake(0.119,0.504);
        case StrataArtZL: return land?CGPointMake(0.2038,0.1827):CGPointMake(0.283,0.504);
        case StrataArtR: return land?CGPointMake(0.8006,0.1827):CGPointMake(0.719,0.504);
        case StrataArtZR: return land?CGPointMake(0.8757,0.1827):CGPointMake(0.879,0.504);
        case StrataArtMinus: return land?CGPointMake(0.4122,0.7982):CGPointMake(0.3452,0.9357);
        case StrataArtPlus: return land?CGPointMake(0.5869,0.7994):CGPointMake(0.6559,0.9339);
        default: return CGPointMake(NAN,NAN);
    }
}
// Shell identity and global button finish are independent. An empty legacy
// theme ID uses the previously selected finish as its initial shell.
static BOOL ZNUsesAMOLEDShell(NSString *identifier, BOOL buttonDark) {
    return identifier.length ? ([identifier isEqualToString:@"amoled"] || [identifier isEqualToString:@"switch-neon"] || [identifier isEqualToString:@"switch-blue-red"]) : buttonDark;
}
static void ZNVisitControllerKeys(BOOL land, BOOL pearlSizes, void (^visit)(NSString *,CGPoint,CGSize,NSInteger,NSString *)) {
    const NSInteger roles[]={StrataArtL,StrataArtZL,StrataArtR,StrataArtZR,StrataArtMinus,StrataArtPlus,StrataArtDpad,StrataArtLeftStick,StrataArtRightStick};
    NSArray *labels=@[@"L",@"ZL",@"R",@"ZR",@"−",@"+",@"",@"",@""];
    for (NSUInteger i=0;i<9;i++) {
        NSInteger role=roles[i];
        CGPoint centre=role==StrataArtDpad?StrataArtDpadCentre(land):(role==StrataArtLeftStick||role==StrataArtRightStick)?StrataArtStickCentre(land,role==StrataArtRightStick):StrataNxPressCentre(CGPointZero,role,land);
        CGSize px;
        if (i<4) px=land?CGSizeMake(88,44):(pearlSizes?CGSizeMake(150,70):CGSizeMake(120,39));
        else if (i<6) px=land?CGSizeMake(70,70):(pearlSizes?CGSizeMake(114,114):CGSizeMake(62,58));
        else {
            CGFloat side=i==6?(land?204:(pearlSizes?366:194)):(land?172:(pearlSizes?260:146));
            px=CGSizeMake(side,side);
        }
        visit([NSString stringWithFormat:@"role%ld",(long)role],centre,px,role,labels[i]);
    }
    NSArray *face=@[@"A",@"B",@"X",@"Y"];
    for (int i=0;i<4;i++) {
        CGFloat side=land?90:(pearlSizes?128:93);
        visit([NSString stringWithFormat:@"face%d",i],StrataArtFaceCentre(land,i),CGSizeMake(side,side),StrataArtFace,face[i]);
    }
    CGFloat side=land?84:(pearlSizes?120:72);
    visit(@"gear",StrataArtGearCentre(land),CGSizeMake(side,side),StrataArtNoMapping,@"⚙︎");
}
static BOOL ZNIsStickSprite(NSInteger kind) {
    return kind==StrataArtLeftStick||kind==StrataArtRightStick;
}
static void ZNDrawControllerSpriteBody(CGSize pixels, NSInteger kind, NSString *label, BOOL dark) {
    CGPoint mid=CGPointMake(pixels.width*.5,pixels.height*.5);
    BOOL shoulder=kind==StrataArtL||kind==StrataArtR||kind==StrataArtZL||kind==StrataArtZR;
    if (kind==StrataArtDpad) {
        StrataNxBuiltDPad(mid,MIN(pixels.width,pixels.height)*.46,dark);
    } else if (kind==StrataArtFace) {
        static NSDictionary<NSString *, NSArray<NSNumber *> *> *faceColors;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            faceColors = @{
                @"A": @[@0.86,@0.20,@0.23], @"B": @[@0.20,@0.58,@0.32],
                @"X": @[@0.20,@0.46,@0.82], @"Y": @[@0.88,@0.66,@0.16]
            };
        });
        NSArray<NSNumber *> *rgb = faceColors[label] ?: @[@0.35,@0.42,@0.55];
        UIColor *base = [UIColor colorWithRed:rgb[0].doubleValue green:rgb[1].doubleValue blue:rgb[2].doubleValue alpha:1];
        UIColor *top = [base colorWithAlphaComponent:(dark ? 0.96 : 1.0)];
        UIColor *bottom = [UIColor colorWithRed:rgb[0].doubleValue*0.58 green:rgb[1].doubleValue*0.58 blue:rgb[2].doubleValue*0.58 alpha:1];
        CGRect rect = CGRectInset((CGRect){CGPointZero,pixels},3,3);
        UIBezierPath *face = [UIBezierPath bezierPathWithOvalInRect:rect];
        StrataNxBuiltGradient(face,top,bottom);
        face.lineWidth = 2.4;
        [[UIColor colorWithWhite:(dark ? 0.72 : 1.0) alpha:0.88] setStroke];
        [face stroke];
        UIBezierPath *shine = [UIBezierPath bezierPathWithOvalInRect:CGRectInset(rect,4,4)];
        shine.lineWidth = 1.2;
        [[UIColor colorWithWhite:1 alpha:(dark ? 0.28 : 0.55)] setStroke];
        [shine stroke];
        NSDictionary *attrs = @{
            NSFontAttributeName: [UIFont systemFontOfSize:MIN(pixels.width,pixels.height)*0.39 weight:UIFontWeightBold],
            NSForegroundColorAttributeName: UIColor.whiteColor
        };
        CGSize textSize = [label sizeWithAttributes:attrs];
        [label drawAtPoint:CGPointMake(mid.x-textSize.width*0.5,mid.y-textSize.height*0.5) withAttributes:attrs];
    } else if (ZNIsStickSprite(kind)) {
        CGRect rim=CGRectInset((CGRect){CGPointZero,pixels},3,3);
        UIBezierPath *ring=[UIBezierPath bezierPathWithOvalInRect:rim];
        StrataNxBuiltGradient(ring,[UIColor colorWithWhite:dark?.28:.68 alpha:1],[UIColor colorWithWhite:dark?.06:.38 alpha:1]);
        UIBezierPath *well=[UIBezierPath bezierPathWithOvalInRect:CGRectInset(rim,pixels.width*.09,pixels.height*.09)];
        [[UIColor colorWithWhite:dark?.035:.24 alpha:1] setFill]; [well fill];
    } else {
        StrataNxBuiltKey(mid,CGSizeMake(pixels.width-5,pixels.height-5),label,dark,!shoulder);
    }
}
static void ZNDrawControllerPreview(CGRect bounds, UIImage *image, BOOL wide, BOOL dark) {
    BOOL land=bounds.size.width>bounds.size.height;
    CGSize ref=land?CGSizeMake(1792,1008):CGSizeMake(923,2000);
    CGContextRef ctx=UIGraphicsGetCurrentContext(); if (!ctx) return;
    ZNVisitControllerKeys(land,!dark||StrataNxIsPreparedPhoto(image),^(NSString *key, CGPoint centre, CGSize pixels, NSInteger kind, NSString *label){
        BOOL goldLink = [objc_getAssociatedObject(image,&LinkAwakeningGoldArtworkKey) boolValue];
        if (goldLink && (kind==StrataArtZL || kind==StrataArtZR || kind==StrataArtLeftStick || kind==StrataArtRightStick)) return;
        CGRect art=StrataNxControlFrame(bounds,image,wide,centre.x);
        CGFloat scale=MIN(art.size.width/ref.width,art.size.height/ref.height);
        if (!isfinite(scale)||scale<=0) return;
        CGSize size=CGSizeMake(MAX(8,pixels.width*scale),MAX(8,pixels.height*scale));
        CGContextSaveGState(ctx);
        CGContextTranslateCTM(ctx,art.origin.x+centre.x*art.size.width-size.width*.5,
                                    art.origin.y+centre.y*art.size.height-size.height*.5);
        CGContextScaleCTM(ctx,size.width/pixels.width,size.height/pixels.height);
        ZNDrawControllerSpriteBody(pixels,kind,label,dark);
        if (ZNIsStickSprite(kind)) {
            CGFloat d=MIN(pixels.width,pixels.height)*.67*.94;
            StrataNxBuiltKey(CGPointMake(pixels.width*.5,pixels.height*.5),CGSizeMake(d,d),@"",dark,YES);
        }
        CGContextRestoreGState(ctx);
    });
}

static CGRect StrataNxPressFrame(CGRect art, CGPoint p, NSInteger role, BOOL land) {
    CGPoint centre=StrataNxPressCentre(p,role,land);
    if (!isfinite(centre.x)||!isfinite(centre.y)) return CGRectNull;
    CGFloat w=art.size.width,h=art.size.height,width=0,height=0;
    switch (role) {
        case StrataArtL: case StrataArtZL: case StrataArtR: case StrataArtZR:
            width=w*(land?0.046:0.135);height=h*(land?0.035:0.016);break;
        case StrataArtMinus: case StrataArtPlus:
            width=w*(land?0.036:0.075);height=h*(land?0.059:0.027);break;
        case StrataArtDpad:
            width=w*(land?0.035:0.077);height=h*(land?0.066:0.035);break;
        case StrataArtLeftStick: case StrataArtRightStick: {
            CGFloat side=MIN(w*(land?0.069:0.118),h*(land?0.116:0.054));
            width=side;height=side;break;
        }
        case StrataArtFace:
            width=w*(land?0.050:0.119);height=h*(land?0.088:0.055);break;
        default: return CGRectNull;
    }
    width=MAX(9,width);height=MAX(9,height);
    return CGRectMake(CGRectGetMinX(art)+centre.x*w-width*0.5,
                      CGRectGetMinY(art)+centre.y*h-height*0.5,width,height);
}

void StrataNxTrimSkinPreviewCache(void);

 // Decode user-supplied skin artwork at a bounded pixel size.
static UIImage *StrataNxLoadCustomSkinImage(NSURL *url) {
    if (!url.isFileURL) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!source) return nil;
    NSDictionary *options = @{
        (__bridge id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (__bridge id)kCGImageSourceShouldCacheImmediately: @YES,
        (__bridge id)kCGImageSourceThumbnailMaxPixelSize: @2048
    };
    CGImageRef decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!decoded) return nil;
    UIImage *image = [UIImage imageWithCGImage:decoded scale:UIScreen.mainScreen.scale orientation:UIImageOrientationUp];
    CGImageRelease(decoded);
    return image;
}

@interface StrataNxSkinView : UIView
@property(nonatomic, readonly) UIImage *portraitArtwork;
@property(nonatomic, readonly) UIImage *landscapeArtwork;
@property(nonatomic, strong) UIImage *activeArtwork;
@property(nonatomic) BOOL activeArtworkPortrait;
@property(nonatomic) CGRect lastArtworkLayoutBounds;
@property(nonatomic) BOOL fullScreenMode;
- (UIImage *)artworkForPortrait:(BOOL)portrait;
@property(nonatomic) BOOL darkTheme; // shell only
@property(nonatomic) BOOL buttonDark; // shared global controller finish
@property(nonatomic, copy) NSString *sharedGroup;
@property(nonatomic, copy) NSArray<NSDictionary *> *customSkinItems;
@property(nonatomic, copy) NSArray<UIImage *> *customSkinImages;
@property(nonatomic, strong) UIColor *customThemeTint;
@property(nonatomic, copy) NSString *themeIdentifier;
@property(nonatomic, weak) UIView *mappedPad;
@property(nonatomic, strong) NSMutableDictionary<NSValue *, CAGradientLayer *> *pressLayers;
@property(nonatomic, strong) NSMutableArray<CAGradientLayer *> *sparePressLayers;
@property(nonatomic, strong) NSMutableDictionary<NSString *, CALayer *> *znSprites;
@property(nonatomic, strong) NSMutableDictionary<NSValue *, NSString *> *znTouchSprites;
@property(nonatomic) CGRect znSpriteBounds;
@property(nonatomic, weak) UIControl *znGearControl;
@property(nonatomic) BOOL znGearPressed;
@property(nonatomic) CFTimeInterval znLastGearDown;
- (void)znLayoutSprites;
- (void)znBindGear:(UIControl *)gear;
- (void)znResetSprites;
- (void)znTrackSpriteTouches:(NSSet<UITouch *> *)touches ending:(BOOL)ending pad:(UIView *)pad;
@property(nonatomic) BOOL znAnimate;
@property(nonatomic) BOOL znHaptic;
@property(nonatomic) BOOL znSound;
@property(nonatomic) BOOL znReleaseSound;
@property(nonatomic) BOOL znAutoHide;
@property(nonatomic) BOOL znControlsHidden;
@property(nonatomic) CGFloat znIntensity;
@property(nonatomic, strong) UIImpactFeedbackGenerator *znLight;
@property(nonatomic, strong) UIImpactFeedbackGenerator *znMedium;
@property(nonatomic, strong) AVAudioPlayer *znDownPlayer;
@property(nonatomic, strong) AVAudioPlayer *znUpPlayer;
- (void)znRefreshControllerVisibility;
- (void)znLoadFeedback;
- (void)strataTrackTouches:(NSSet<UITouch *> *)touches ending:(BOOL)ending;
- (void)loadCustomSkinLayers;
- (void)drawCustomSkinLayersPortrait:(BOOL)portrait artworkFrame:(CGRect)artworkFrame;
- (NSInteger)nativeRoleForPoint:(CGPoint)point pad:(UIView *)pad;
- (CGRect)nativeFeedbackFrameForRole:(NSInteger)role point:(CGPoint)point pad:(UIView *)pad;
@end
// Tiny original synthesized mechanical tick. No copyrighted samples or audio-session reconfiguration.
static NSData *ZNControllerClickData(BOOL release) {
    const uint32_t rate = 22050, count = 441, bytes = count * 2;
    NSMutableData *data = [NSMutableData dataWithCapacity:44+bytes];
    [data appendBytes:"RIFF" length:4];
    uint32_t riff = 36+bytes, fmt = 16, byteRate = rate*2;
    uint16_t pcm = 1, channels = 1, align = 2, bits = 16;
    [data appendBytes:&riff length:4]; [data appendBytes:"WAVEfmt " length:8];
    [data appendBytes:&fmt length:4]; [data appendBytes:&pcm length:2];
    [data appendBytes:&channels length:2]; [data appendBytes:&rate length:4];
    [data appendBytes:&byteRate length:4]; [data appendBytes:&align length:2];
    [data appendBytes:&bits length:2]; [data appendBytes:"data" length:4];
    [data appendBytes:&bytes length:4];
    uint32_t seed = 31;
    for (uint32_t i=0;i<count;i++) {
        double t=(double)i/rate;
        seed=1664525u*seed+1013904223u;
        double noise=((double)((seed>>16)&65535)/32768.0)-1.0;
        double envelope=exp(-t*(release?320:245))*MIN(1.0,(double)i/4.0);
        int16_t sample=(int16_t)((noise*.55+sin(t*(release?1100:720)*2*M_PI)*.45)*envelope*11000);
        [data appendBytes:&sample length:2];
    }
    return data;
}
@implementation StrataNxSkinView
- (void)znLoadFeedback {
    NSUserDefaults *prefs = [[NSUserDefaults alloc] initWithSuiteName:self.sharedGroup];
    self.znAnimate = [prefs objectForKey:@"ZNRealAnimate"] ? [prefs boolForKey:@"ZNRealAnimate"] : YES;
    self.znHaptic = [prefs boolForKey:@"ZNRealHaptic"];
    self.znSound = [prefs boolForKey:@"ZNRealSound"];
    self.znReleaseSound = [prefs boolForKey:@"ZNRealReleaseSound"];
    self.znAutoHide = [prefs objectForKey:@"ZNRealAutoHide"] ? [prefs boolForKey:@"ZNRealAutoHide"] : YES;
    self.znIntensity = [prefs objectForKey:@"ZNRealIntensity"] ? MAX(0,MIN(1,[prefs doubleForKey:@"ZNRealIntensity"])) : .65;
    CGFloat volume = [prefs objectForKey:@"ZNRealVolume"] ? MAX(0,MIN(1,[prefs doubleForKey:@"ZNRealVolume"])) : .25;
    if (self.znHaptic) {
        self.znLight = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
        self.znMedium = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
        [self.znLight prepare]; [self.znMedium prepare];
    }
    if (self.znSound) {
        self.znDownPlayer = [[AVAudioPlayer alloc] initWithData:ZNControllerClickData(NO) error:nil];
        self.znDownPlayer.volume=volume; [self.znDownPlayer prepareToPlay];
        if (self.znReleaseSound) {
            self.znUpPlayer = [[AVAudioPlayer alloc] initWithData:ZNControllerClickData(YES) error:nil];
            self.znUpPlayer.volume=volume; [self.znUpPlayer prepareToPlay];
        }
    }
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(znControllerChanged:) name:GCControllerDidConnectNotification object:nil];
    [center addObserver:self selector:@selector(znControllerChanged:) name:GCControllerDidDisconnectNotification object:nil];
    [center addObserver:self selector:@selector(znControllerChanged:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [center addObserver:self selector:@selector(znTrimIdleSkinCache:) name:UIApplicationDidReceiveMemoryWarningNotification object:nil];
    [center addObserver:self selector:@selector(znTrimIdleSkinCache:) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [self znRefreshControllerVisibility];
}
- (void)znTrimIdleSkinCache:(NSNotification *)note {
    StrataNxTrimSkinPreviewCache();

    // A memory warning is also a chance to downsample the active cosmetic
    // artwork. This never changes NxNative's game framebuffer or render scale.
    if (![note.name isEqualToString:UIApplicationDidReceiveMemoryWarningNotification]) return;
    NSUserDefaults *prefs = [[NSUserDefaults alloc] initWithSuiteName:self.sharedGroup];
    NSString *memoryMode = [prefs stringForKey:@"ZNSkinMemoryModeV1"] ?: @"balanced";
    if (![prefs boolForKey:@"ZNAdaptiveSkinMemoryV1"] || [memoryMode isEqualToString:@"quality"]) return;

    id profiles = [prefs dictionaryForKey:@"ZNGameOptimizationOverridesV1"];
    NSString *identifier = NSUserDefaults.lcGuestAppId.lowercaseString ?: @"";
    id override = profiles[identifier];
    NSString *profile = [override isKindOfClass:NSString.class]
        ? override : ([prefs stringForKey:@"ZNGameOptimizationProfileV1"] ?: @"balanced");
    if (![profile isEqualToString:@"stable"] && ![profile isEqualToString:@"balanced"]) return;

    size_t available = os_proc_available_memory();
    NSProcessInfoThermalState thermal = NSProcessInfo.processInfo.thermalState;
    if ((available > 0 && available < 768ULL * 1024 * 1024) ||
        thermal >= NSProcessInfoThermalStateSerious) {
        self.activeArtwork = nil;
        [self setNeedsDisplay];
    }
}
- (void)znControllerChanged:(NSNotification *)note {
    (void)note;
    dispatch_async(dispatch_get_main_queue(), ^{ [self znRefreshControllerVisibility]; });
}
- (void)znRefreshControllerVisibility {
    BOOL connected = NO;
    if (self.znAutoHide) {
        for (GCController *controller in GCController.controllers) {
            if (controller.extendedGamepad && !controller.isSnapshot) { connected=YES; break; }
        }
    }
    UIView *pad = self.mappedPad;
    if (!pad) return;
    BOOL changed = self.znControlsHidden != connected;
    self.znControlsHidden=connected;
    objc_setAssociatedObject(pad,&ZNRealControllerHiddenKey,@(connected),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (self.fullScreenMode) {
        @try {
            id controls = [pad valueForKey:@"controls"];
            if ([controls isKindOfClass:CALayer.class]) {
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                ((CALayer *)controls).opacity = connected ? 0 : .65;
                [CATransaction commit];
            }
        } @catch (__unused NSException *e) {}
    }
    if (!changed) return;
    [self znResetSprites];
    for (NSString *key in self.znSprites) self.znSprites[key].hidden=connected && ![key isEqualToString:@"gear"];
    if (connected) {
        // Clear in-flight press highlights; do not reset the guest's physical HID.
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        for (CAGradientLayer *layer in self.pressLayers.allValues) {
            [layer removeAllAnimations]; layer.opacity=0; layer.transform=CATransform3DIdentity;
            [self.sparePressLayers addObject:layer];
        }
        [self.pressLayers removeAllObjects];
        for (CAGradientLayer *layer in self.sparePressLayers) {
            [layer removeAllAnimations]; layer.opacity=0; layer.transform=CATransform3DIdentity;
        }
        [CATransaction commit];
    }
    [self setNeedsDisplay];
    [pad.superview setNeedsLayout];
}
- (void)znClick:(BOOL)release role:(NSInteger)role {
    if (!release && self.znHaptic && self.znIntensity>0) {
        BOOL firm = role==StrataArtL||role==StrataArtR||role==StrataArtZL||role==StrataArtZR;
        UIImpactFeedbackGenerator *generator = firm ? self.znMedium : self.znLight;
        [generator impactOccurredWithIntensity:self.znIntensity];
        [generator prepare];
    }
    AVAudioPlayer *player=release?self.znUpPlayer:self.znDownPlayer;
    if (player) { player.currentTime=0; [player play]; }
}
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.userInteractionEnabled = NO;
        self.opaque = NO;
        self.backgroundColor = UIColor.clearColor;
        self.contentMode = UIViewContentModeRedraw;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.tag = StrataNxSkinViewTag;
        self.znSprites=[NSMutableDictionary new];
        self.znTouchSprites=[NSMutableDictionary new];
        self.pressLayers=[NSMutableDictionary new];
        self.sparePressLayers=[NSMutableArray arrayWithCapacity:10];
        // Pool GPU-composited pearl/champagne texture layers BEFORE gameplay.
        // No allocations, glow shadow or skin bitmap redraw on every press.
        for (NSUInteger i=0;i<10;i++) {
            CAGradientLayer *shine=[CAGradientLayer layer];
            shine.colors=@[
                (__bridge id)[UIColor colorWithWhite:1 alpha:0.62].CGColor,
                (__bridge id)[UIColor colorWithWhite:1 alpha:0.24].CGColor,
                (__bridge id)[UIColor colorWithRed:0.88 green:0.80 blue:0.64 alpha:0.14].CGColor
            ];
            shine.locations=@[@0.0,@0.46,@1.0];
            shine.startPoint=CGPointMake(0.25,0);
            shine.endPoint=CGPointMake(0.70,1);
            shine.borderColor=[UIColor colorWithRed:0.77 green:0.65 blue:0.44 alpha:0.55].CGColor;
            shine.borderWidth=0.85;
            shine.masksToBounds=YES;
            shine.opacity=0;
            shine.zPosition=2;
            shine.actions=@{@"position":[NSNull null],@"bounds":[NSNull null],
                            @"opacity":[NSNull null],@"transform":[NSNull null],
                            @"cornerRadius":[NSNull null]};
            [self.layer addSublayer:shine];
            [self.sparePressLayers addObject:shine];
        }
        self.accessibilityIdentifier = @"strata.nxnative.cosmetic-skin";
    }
    return self;
}
- (void)setDarkTheme:(BOOL)darkTheme {
    _darkTheme = darkTheme;
    // The active theme also colors the press response in Full Screen mode.
    NSArray *colors = self.customThemeTint ? @[
        (__bridge id)[self.customThemeTint colorWithAlphaComponent:0.64].CGColor,
        (__bridge id)[self.customThemeTint colorWithAlphaComponent:0.36].CGColor,
        (__bridge id)[self.customThemeTint colorWithAlphaComponent:0.18].CGColor
    ] : darkTheme ? @[
        (__bridge id)[UIColor colorWithRed:0.75 green:0.81 blue:0.88 alpha:0.39].CGColor,
        (__bridge id)[UIColor colorWithRed:0.59 green:0.65 blue:0.73 alpha:0.28].CGColor,
        (__bridge id)[UIColor colorWithRed:0.33 green:0.40 blue:0.48 alpha:0.16].CGColor
    ] : @[
        (__bridge id)[UIColor colorWithWhite:1 alpha:0.62].CGColor,
        (__bridge id)[UIColor colorWithWhite:1 alpha:0.24].CGColor,
        (__bridge id)[UIColor colorWithRed:0.88 green:0.80 blue:0.64 alpha:0.14].CGColor
    ];
    UIColor *edge = self.customThemeTint ? [self.customThemeTint colorWithAlphaComponent:0.72] : darkTheme
        ? [UIColor colorWithRed:0.57 green:0.64 blue:0.72 alpha:0.53]
        : [UIColor colorWithRed:0.77 green:0.65 blue:0.44 alpha:0.55];
    for (CAGradientLayer *layer in self.sparePressLayers) {
        layer.colors = colors;
        layer.borderColor = edge.CGColor;
    }
}
- (void)loadCustomSkinLayers {
    self.customSkinItems = @[];
    self.customSkinImages = @[];
    if (!self.sharedGroup.length) return;
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:self.sharedGroup];
    self.themeIdentifier = [defaults stringForKey:@"ZNCustomSkinThemeID"];
    // AMOLED is a complete skin preset: its controls must stay dark even when
    // the legacy global button-finish preference is still set to Pearl.
    self.buttonDark = [[defaults stringForKey:StrataNxSkinStyleKey] isEqualToString:@"amoled"] ||
                      [self.themeIdentifier isEqualToString:@"amoled"];
    self.customThemeTint = StrataNxCustomThemeColor(self.themeIdentifier);
    self.darkTheme = ZNUsesAMOLEDShell(self.themeIdentifier,self.buttonDark);
    if (self.fullScreenMode) { [self setDarkTheme:self.darkTheme]; return; }
    NSURL *container = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:self.sharedGroup];
    if (!container) return;
    NSData *data = [defaults dataForKey:@"ZNCustomSkinMainLayersV1"];
    NSArray *items = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![items isKindOfClass:NSArray.class]) return;
    NSURL *folder = [container URLByAppendingPathComponent:@"ZNCustomSkins" isDirectory:YES];
    NSMutableArray *validItems = [NSMutableArray array];
    NSMutableArray *images = [NSMutableArray array];
    for (id value in items) {
        if (validItems.count >= 6) break;
        if (![value isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *item = value;
        NSString *filename = item[@"filename"];
        if (![filename isKindOfClass:NSString.class] || !filename.length ||
            ![filename.lastPathComponent isEqualToString:filename] || [filename containsString:@".."] ||
            ![item[@"x"] isKindOfClass:NSNumber.class] || ![item[@"y"] isKindOfClass:NSNumber.class] ||
            ![item[@"width"] isKindOfClass:NSNumber.class] || ![item[@"portrait"] isKindOfClass:NSNumber.class]) continue;
        UIImage *image = StrataNxLoadCustomSkinImage([folder URLByAppendingPathComponent:filename]);
        if (!image || !image.CGImage) continue;
        [validItems addObject:item]; [images addObject:image];
    }
    self.customSkinItems = validItems;
    self.customSkinImages = images;
}
- (void)drawCustomSkinLayersPortrait:(BOOL)portrait artworkFrame:(CGRect)artworkFrame {
    CGContextRef context = UIGraphicsGetCurrentContext();
    if (!context || self.customSkinItems.count == 0 || CGRectIsEmpty(artworkFrame)) return;
    CGContextSaveGState(context);
    CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
    for (NSUInteger index = 0; index < self.customSkinItems.count; index++) {
        NSDictionary *item = self.customSkinItems[index];
        if ([item[@"portrait"] boolValue] != portrait) continue;
        UIImage *image = self.customSkinImages[index];
        CGFloat x = MIN(0.97, MAX(0.03, [item[@"x"] doubleValue]));
        CGFloat y = MIN(0.97, MAX(0.03, [item[@"y"] doubleValue]));
        CGFloat width = MIN(0.75, MAX(0.08, [item[@"width"] doubleValue])) * artworkFrame.size.width;
        CGFloat height = width * image.size.height / MAX(1, image.size.width);
        CGRect frame = CGRectMake(CGRectGetMinX(artworkFrame) + x * artworkFrame.size.width - width * 0.5,
                                  CGRectGetMinY(artworkFrame) + y * artworkFrame.size.height - height * 0.5,
                                  width, height);
        [image drawInRect:frame blendMode:kCGBlendModeNormal alpha:1];
    }
    CGContextRestoreGState(context);
}
// Load only the current orientation. The old image is released on rotation;
// no image allocation during steady-state input or gameplay.
- (UIImage *)artworkForPortrait:(BOOL)portrait {
    if (self.activeArtwork && self.activeArtworkPortrait == portrait) return self.activeArtwork;
    self.activeArtwork = nil;
    self.activeArtworkPortrait = portrait;
    NSUserDefaults *prefs = [[NSUserDefaults alloc] initWithSuiteName:self.sharedGroup];
    NSString *memoryMode=[prefs stringForKey:@"ZNSkinMemoryModeV1"] ?: @"balanced";
    BOOL lowMemory=[memoryMode isEqualToString:@"performance"] ||
        (![memoryMode isEqualToString:@"quality"] && [prefs boolForKey:@"ZNBetaLowMemory"]);
    id profiles=[prefs dictionaryForKey:@"ZNGameOptimizationOverridesV1"];
    NSString *identifier=NSUserDefaults.lcGuestAppId.lowercaseString ?: @"";
    id override=profiles[identifier];
    NSString *profile=[override isKindOfClass:NSString.class] ? override : ([prefs stringForKey:@"ZNGameOptimizationProfileV1"] ?: @"balanced");
    if ([prefs boolForKey:@"ZNAdaptiveSkinMemoryV1"] &&
        ([profile isEqualToString:@"stable"] || [profile isEqualToString:@"balanced"]) &&
        ![memoryMode isEqualToString:@"quality"]) {
        size_t available = os_proc_available_memory();
        NSProcessInfoThermalState thermal = NSProcessInfo.processInfo.thermalState;
        // Begin cosmetic downsampling at Warning headroom; preserve the
        // original 1x game render scale and all guest renderer settings.
        if ((available > 0 && available < 768ULL * 1024 * 1024) ||
            thermal >= NSProcessInfoThermalStateSerious) lowMemory = YES;
    }
    self.activeArtwork = StrataNxLoadThemeArtwork(self.themeIdentifier, portrait, NO, lowMemory, NO)
        ?: StrataNxBuiltinArtwork(portrait,self.darkTheme,NO);
    return self.activeArtwork;
}
- (UIImage *)portraitArtwork { return [self artworkForPortrait:YES]; }
- (UIImage *)landscapeArtwork { return [self artworkForPortrait:NO]; }
- (void)layoutSubviews {
    [super layoutSubviews];
    if (self.fullScreenMode) return;
    // Skip bitmap redraws on repeated layout passes with identical bounds.
    // The game-layout hook still invalidates when the display aperture moves.
    if (CGRectIsEmpty(self.bounds)) return;
    if (!CGRectEqualToRect(self.lastArtworkLayoutBounds,self.bounds) || !self.activeArtwork) {
        self.lastArtworkLayoutBounds=self.bounds;
        [self artworkForPortrait:self.bounds.size.height > self.bounds.size.width];
        [self setNeedsDisplay];
    }
    [self znLayoutSprites];
}
#include "ZNRealControllerSprites.h"
- (NSInteger)nativeRoleForPoint:(CGPoint)point pad:(UIView *)pad {
    if (!pad || CGRectIsEmpty(pad.bounds)) return StrataArtNoMapping;
    CGFloat rx = MAX(22, pad.bounds.size.width * 0.065);
    CGFloat ry = MAX(20, pad.bounds.size.height * 0.065);
    const int nativeButtons[] = {6, 8, 9, 7};
    const NSInteger roles[] = {StrataArtL, StrataArtZL, StrataArtZR, StrataArtR};
    for (NSUInteger i = 0; i < 4; i++) {
        CGPoint center = StrataArtNativeButton(pad, @selector(dropCenter:), nativeButtons[i]);
        if (isfinite(center.x) && fabs(point.x-center.x) <= rx && fabs(point.y-center.y) <= ry) return roles[i];
    }
    CGRect minus = StrataArtNativePill(pad, 11);
    if (!CGRectIsNull(minus) && CGRectContainsPoint(CGRectInset(minus, -12, -12), point)) return StrataArtMinus;
    CGRect plus = StrataArtNativePill(pad, 10);
    if (!CGRectIsNull(plus) && CGRectContainsPoint(CGRectInset(plus, -12, -12), point)) return StrataArtPlus;
    CGFloat faceRadius = MIN(pad.bounds.size.width * 0.075, pad.bounds.size.height * 0.075);
    for (int i = 0; i < 4; i++) {
        CGPoint center = StrataArtNativeButton(pad, @selector(facePos:), i);
        if (isfinite(center.x) && hypot(point.x-center.x, point.y-center.y) <= faceRadius) return StrataArtFace;
    }
    CGPoint dpad = StrataArtNativePoint(pad, @selector(dpadCenter));
    CGFloat dpadRadius = 0;
    if ([pad respondsToSelector:@selector(dpadR)]) {
        CGFloat (*imp)(id, SEL) = (void *)[pad methodForSelector:@selector(dpadR)];
        dpadRadius = imp(pad, @selector(dpadR));
    }
    if (isfinite(dpad.x) && dpadRadius > 0 && fabs(point.x-dpad.x) <= dpadRadius*1.25 && fabs(point.y-dpad.y) <= dpadRadius*1.25) return StrataArtDpad;
    CGPoint left = StrataArtNativePoint(pad, @selector(stickHome));
    CGFloat leftRadius = StrataArtNativeRadius(pad, 0);
    if (isfinite(left.x) && leftRadius > 0 && hypot(point.x-left.x,point.y-left.y) <= leftRadius*1.4) return StrataArtLeftStick;
    CGRect safe = CGRectNull;
    SEL safeSelector = NSSelectorFromString(@"safe");
    if ([pad respondsToSelector:safeSelector]) {
        CGRect (*get)(id, SEL) = (void *)[pad methodForSelector:safeSelector];
        safe = get(pad, safeSelector);
    }
    if (CGRectIsNull(safe) || CGRectIsEmpty(safe)) safe = pad.bounds;
    CGPoint right = CGPointMake(CGRectGetMaxX(safe)-MAX(8,safe.size.width*0.055), CGRectGetMinY(safe)+safe.size.height*0.52);
    CGFloat rightRadius = StrataArtNativeRadius(pad, 1);
    if (rightRadius > 0 && hypot(point.x-right.x,point.y-right.y) <= rightRadius*1.4) return StrataArtRightStick;
    return StrataArtNoMapping;
}
- (CGRect)nativeFeedbackFrameForRole:(NSInteger)role point:(CGPoint)point pad:(UIView *)pad {
    if (role == StrataArtMinus) return [self convertRect:StrataArtNativePill(pad, 11) fromView:pad];
    if (role == StrataArtPlus) return [self convertRect:StrataArtNativePill(pad, 10) fromView:pad];
    CGPoint center = point;
    CGFloat side = MIN(pad.bounds.size.width*0.14,pad.bounds.size.height*0.11);
    if (role == StrataArtL || role == StrataArtZL || role == StrataArtZR || role == StrataArtR) {
        int button = role == StrataArtL ? 6 : role == StrataArtZL ? 8 : role == StrataArtZR ? 9 : 7;
        center = StrataArtNativeButton(pad,@selector(dropCenter:),button); side = MIN(pad.bounds.size.width*0.16,pad.bounds.size.height*0.10);
    } else if (role == StrataArtFace) {
        CGFloat best=CGFLOAT_MAX;
        for (int i=0;i<4;i++) { CGPoint candidate=StrataArtNativeButton(pad,@selector(facePos:),i); CGFloat d=hypot(point.x-candidate.x,point.y-candidate.y); if (d<best) { best=d;center=candidate; } }
        side=MIN(pad.bounds.size.width*0.105,pad.bounds.size.height*0.085);
    } else if (role == StrataArtDpad) {
        CGFloat radius=MAX(14,pad.bounds.size.width*0.055); side=radius*1.25;
    } else if (role == StrataArtLeftStick || role == StrataArtRightStick) {
        CGFloat radius=StrataArtNativeRadius(pad,role==StrataArtRightStick?1:0);
        side=MAX(24,radius*0.95);
    }
    if (!isfinite(center.x) || !isfinite(center.y)) center=point;
    CGRect frame=CGRectMake(center.x-side*0.5,center.y-side*0.5,side,side);
    return [self convertRect:frame fromView:pad];
}
- (void)strataTrackTouches:(NSSet<UITouch *> *)touches ending:(BOOL)ending {
    UIView *pad=self.mappedPad;
    if (!pad||!self.superview||touches.count==0) return;
    if (self.znControlsHidden && !ending) return;
    if (!self.fullScreenMode && self.znSprites.count) {
        [self znTrackSpriteTouches:touches ending:ending pad:pad];
        return;
    }
    BOOL land=self.bounds.size.width>self.bounds.size.height;
    UIImage *image=self.fullScreenMode ? nil : (land?self.landscapeArtwork:self.portraitArtwork);
    if (!self.fullScreenMode && !image) return;
    BOOL wide=StrataNxIsWideSkin(self);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (UITouch *touch in touches) {
        NSValue *key=[NSValue valueWithNonretainedObject:touch];
        CAGradientLayer *shine=self.pressLayers[key];
        if (ending) {
            if (!shine) continue;
            if (touch.phase==UITouchPhaseEnded) [self znClick:YES role:StrataArtNoMapping];
            // Native touch-up already completed; visual spring never delays HID.
            [shine removeAllAnimations];
            CABasicAnimation *fade=[CABasicAnimation animationWithKeyPath:@"opacity"];
            fade.fromValue=@(shine.opacity);fade.toValue=@0;
            fade.duration=self.znAnimate ? 0.075 : 0;
            fade.timingFunction=[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
            CABasicAnimation *lift=[CABasicAnimation animationWithKeyPath:@"transform"];
            lift.fromValue=[NSValue valueWithCATransform3D:shine.transform];
            lift.toValue=[NSValue valueWithCATransform3D:CATransform3DIdentity];
            lift.duration=self.znAnimate ? 0.075 : 0;
            lift.timingFunction=[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
            shine.opacity=0;
            shine.transform=CATransform3DIdentity;
            if (self.znAnimate) {
                [shine addAnimation:fade forKey:@"zn.press.release"];
                [shine addAnimation:lift forKey:@"zn.press.lift"];
            }
            [self.pressLayers removeObjectForKey:key];
            [self.sparePressLayers addObject:shine];
            continue;
        }
        NSNumber *number=objc_getAssociatedObject(touch,&StrataNxTouchArtRoleKey);
        NSInteger role=number?number.integerValue:StrataArtNoMapping;
        CGPoint raw=StrataOriginalLocationInView
            ? StrataOriginalLocationInView(touch,@selector(locationInView:),pad)
            : [touch locationInView:pad];
        CGPoint local=self.fullScreenMode ? raw : [self convertPoint:raw fromView:pad];
        if (self.fullScreenMode && role==StrataArtNoMapping) {
            role=[self nativeRoleForPoint:local pad:pad];
            if (role!=StrataArtNoMapping)
                objc_setAssociatedObject(touch,&StrataNxTouchArtRoleKey,@(role),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (role==StrataArtNoMapping) continue;
        BOOL moving=role==StrataArtLeftStick||role==StrataArtRightStick||
                    role==StrataArtFace||role==StrataArtDpad;
        if (shine&&!moving) continue; // no work each frame for digital keys
        CGRect frame=CGRectNull;
        if (self.fullScreenMode) {
            frame=[self nativeFeedbackFrameForRole:role point:local pad:pad];
        } else {
            CGPoint norm=StrataNxNormalizeControlPoint(self.bounds,image,local,wide,role);
            if (!isfinite(norm.x)||!isfinite(norm.y)) continue;
            CGPoint centre=StrataNxPressCentre(norm,role,land);
            CGRect art=StrataNxControlFrame(self.bounds,image,wide,centre.x);
            frame=StrataNxPressFrame(art,norm,role,land);
        }
        if (CGRectIsNull(frame)||CGRectIsEmpty(frame)) continue;
        BOOL newPress = shine == nil;
        if (newPress && touch.phase==UITouchPhaseBegan) [self znClick:NO role:role];
        if (!shine) {
            shine=self.sparePressLayers.lastObject;
            if (!shine) continue; // gameplay still accepts every extra touch
            [self.sparePressLayers removeLastObject];
            self.pressLayers[key]=shine;
            [shine removeAllAnimations];
        }
        shine.frame=frame;
        shine.cornerRadius=MIN(frame.size.width,frame.size.height)*
                           ((role==StrataArtL||role==StrataArtZL||
                             role==StrataArtR||role==StrataArtZR)?0.42:0.50);
        CATransform3D pressed=CATransform3DConcat(CATransform3DMakeScale(0.94,0.94,1),
                                                   CATransform3DMakeTranslation(0,1.4,0));
        shine.transform=pressed;
        shine.opacity=self.znAnimate ? 0.74 : 0;
        if (newPress && self.znAnimate) {
            CABasicAnimation *glow=[CABasicAnimation animationWithKeyPath:@"opacity"];
            glow.fromValue=@0;glow.toValue=@0.74;glow.duration=0.055;
            glow.timingFunction=[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
            CABasicAnimation *press=[CABasicAnimation animationWithKeyPath:@"transform"];
            press.fromValue=[NSValue valueWithCATransform3D:CATransform3DIdentity];
            press.toValue=[NSValue valueWithCATransform3D:pressed];press.duration=0.055;
            press.timingFunction=[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
            [shine addAnimation:glow forKey:@"zn.press.glow"];
            [shine addAnimation:press forKey:@"zn.press.down"];
        }
    }
    [CATransaction commit];
}
// All rectangles below use the SAME normalized artwork coordinates as the
// actual DmGamepad touch map, not physical iPhone point coordinates.
static CGRect StrataNxArtRect(CGRect art, CGRect n) {
    return CGRectMake(art.origin.x + n.origin.x * art.size.width,
                      art.origin.y + n.origin.y * art.size.height,
                      n.size.width * art.size.width,
                      n.size.height * art.size.height);
}
static CGRect StrataNxArtOffset(CGRect n, CGPoint shift) {
    return CGRectOffset(n, shift.x, shift.y);
}

// Draw a small crop of the ORIGINAL imported image at its new location.
// Do not overwrite or mutate the user's imported JPG/PNG on disk.
static void StrataNxDrawArtCrop(UIImage *image, CGRect sourceNorm,
                                 CGRect destinationNorm, CGRect art) {
    CGImageRef original = image.CGImage;
    if (!original) return;
    size_t pxW = CGImageGetWidth(original), pxH = CGImageGetHeight(original);
    CGRect sourcePx = CGRectIntegral(CGRectMake(sourceNorm.origin.x * pxW,
                                               sourceNorm.origin.y * pxH,
                                               sourceNorm.size.width * pxW,
                                               sourceNorm.size.height * pxH));
    CGRect imageBounds = CGRectMake(0, 0, pxW, pxH);
    sourcePx = CGRectIntersection(sourcePx,imageBounds);
    if (CGRectIsNull(sourcePx) || CGRectIsEmpty(sourcePx)) return;
    CGImageRef crop = CGImageCreateWithImageInRect(original,sourcePx);
    if (!crop) return;
    UIImage *patch = [UIImage imageWithCGImage:crop scale:image.scale
                                  orientation:UIImageOrientationUp];
    CGRect dest = StrataNxArtRect(art,destinationNorm);
    CGContextSaveGState(UIGraphicsGetCurrentContext());
    [[UIBezierPath bezierPathWithRoundedRect:dest
                              cornerRadius:MIN(dest.size.width,dest.size.height)*0.18] addClip];
    [patch drawInRect:dest];
    CGContextRestoreGState(UIGraphicsGetCurrentContext());
    CGImageRelease(crop);
}

static void StrataNxDrawRearrangedArtwork(UIImage *image, CGRect art,
                                           BOOL landscape, BOOL darkTheme) {
    if (!image || !image.CGImage) return;
    // Face diamond and right thumbstick from the supplied white-shell art.
    // Portrait and landscape both move actual art, not just invisible hitboxes.
    CGRect face = landscape ? CGRectMake(0.751,0.215,0.178,0.280)
                            : CGRectMake(0.532,0.540,0.416,0.209);
    CGRect look = landscape ? CGRectMake(0.768,0.510,0.145,0.228)
                            : CGRectMake(0.591,0.764,0.308,0.153);
    CGPoint from = StrataArtOriginalFaceGroupCentre(landscape);
    CGPoint to = StrataArtOriginalRightStickCentre(landscape);
    CGPoint delta = CGPointMake(to.x-from.x,to.y-from.y);
    CGRect destFace = StrataNxArtOffset(face,delta);
    CGRect destLook = StrataNxArtOffset(look,CGPointMake(-delta.x,-delta.y));

    // Clear the two original positions first, otherwise both controls remain
    // visible under the newly repositioned artwork.
    // Photo-derived AMOLED art needs a black/graphite erasure surface;
    // previously the white-only patch created glaring squares on dark.
    UIColor *shell = darkTheme ? StrataNxBuiltShell(YES)
                               : [UIColor colorWithWhite:0.970 alpha:1];
    [shell setFill];
    for (NSValue *v in @[[NSValue valueWithCGRect:StrataNxArtRect(art,face)],
                        [NSValue valueWithCGRect:StrataNxArtRect(art,look)]]) {
        CGRect r = v.CGRectValue;
        [[UIBezierPath bezierPathWithRoundedRect:CGRectInset(r,-1,-1)
                                   cornerRadius:MIN(r.size.width,r.size.height)*0.18] fill];
    }
    // Draw from the unmodified file, so the patches never recursively copy
    // an earlier swap. The original artwork remains available in Settings.
    StrataNxDrawArtCrop(image,look,destLook,art);
    StrataNxDrawArtCrop(image,face,destFace,art);

    // R and ZR are the RIGHT-hand shoulder pair visible in the example;
    // swap the printed glyphs to match their swapped native touch roles.
    const CGFloat leftX = landscape ? 0.8006 : 0.7190;
    const CGFloat rightX = landscape ? 0.8757 : 0.8790;
    const CGFloat y = landscape ? 0.1827 : 0.5040;
    CGFloat size = MIN(art.size.width*(landscape ? 0.013 : 0.038),
                       art.size.height*(landscape ? 0.036 : 0.019));
    UIFont *font = [UIFont systemFontOfSize:MAX(8,size) weight:UIFontWeightMedium];
    NSArray<NSString *> *labels = @[@"R",@"ZR"];
    for (int i=0; i<2; i++) {
        CGPoint centre = CGPointMake(art.origin.x+(i ? rightX:leftX)*art.size.width,
                                    art.origin.y+y*art.size.height);
        CGRect erase = CGRectMake(centre.x - size*1.02,centre.y-size*0.66,
                                  size*2.04,size*1.32);
        UIColor *labelGround = darkTheme
            ? [UIColor colorWithRed:0.25 green:0.28 blue:0.32 alpha:1]
            : [UIColor colorWithWhite:0.965 alpha:1];
        [labelGround setFill];
        [[UIBezierPath bezierPathWithRoundedRect:erase cornerRadius:size*0.2] fill];
        NSString *label = labels[i];
        CGSize textSize = [label sizeWithAttributes:@{NSFontAttributeName:font}];
        [label drawAtPoint:CGPointMake(centre.x-textSize.width*0.5,
                                      centre.y-textSize.height*0.5)
           withAttributes:@{NSFontAttributeName:font,
                            NSForegroundColorAttributeName:darkTheme
                                ? [UIColor whiteColor]
                                : [UIColor colorWithWhite:0.43 alpha:1]}];
    }
}

// Small ZN's LIBRARY motif on the LOWER LEFT of the shell, matching the
// launcher's gold Z, jade N and green tilted Link cap. Kept away from D-pad,
// sticks and menu hitboxes. It is purely artwork, never an input target.
// Pixel-for-pixel shape coordinates from the SwiftUI ZN's LIBRARY header,
// rendered at a compact size on the LOWER LEFT of the imported controller.
static void StrataNxPaintLogoPath(UIBezierPath *path, CGRect target,
                                  UIColor *color) {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx || CGRectIsEmpty(target)) return;
    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx,target.origin.x,target.origin.y);
    CGContextScaleCTM(ctx,target.size.width/100.0,target.size.height/100.0);
    [color setFill];
    [path fill];
    CGContextRestoreGState(ctx);
}
static void StrataNxDrawZNBrand(CGRect art, BOOL portrait) {
    CGFloat width = art.size.width * (portrait ? 0.160 : 0.075);
    CGFloat height = width * (43.0/74.0);
    CGFloat x = CGRectGetMinX(art) + art.size.width * (portrait ? 0.066 : 0.090);
    CGFloat y = CGRectGetMinY(art) + art.size.height * (portrait ? 0.923 : 0.758);
    CGRect frame = CGRectMake(x,y,width,height);

    UIBezierPath *z = [UIBezierPath bezierPath];
    [z moveToPoint:CGPointMake(5,36)];
    [z addQuadCurveToPoint:CGPointMake(20,6) controlPoint:CGPointMake(14,25)];
    for (NSValue *v in @[
      [NSValue valueWithCGPoint:CGPointMake(91,6)],
      [NSValue valueWithCGPoint:CGPointMake(100,0)],
      [NSValue valueWithCGPoint:CGPointMake(91,29)],
      [NSValue valueWithCGPoint:CGPointMake(85,29)],
      [NSValue valueWithCGPoint:CGPointMake(87,18)],
      [NSValue valueWithCGPoint:CGPointMake(77,18)],
      [NSValue valueWithCGPoint:CGPointMake(28,87)],
      [NSValue valueWithCGPoint:CGPointMake(91,87)],
      [NSValue valueWithCGPoint:CGPointMake(99,74)],
      [NSValue valueWithCGPoint:CGPointMake(97,100)],
      [NSValue valueWithCGPoint:CGPointMake(4,100)],
      [NSValue valueWithCGPoint:CGPointMake(11,86)],
      [NSValue valueWithCGPoint:CGPointMake(66,18)],
      [NSValue valueWithCGPoint:CGPointMake(29,18)]
    ]) [z addLineToPoint:v.CGPointValue];
    [z closePath];
    // Cut the same ornamental notches used on the library header.
    [z moveToPoint:CGPointMake(63,51)];
    [z addLineToPoint:CGPointMake(70,45)];
    [z addLineToPoint:CGPointMake(66,59)];
    [z closePath];
    [z moveToPoint:CGPointMake(50,71)];
    [z addLineToPoint:CGPointMake(56,63)];
    [z addLineToPoint:CGPointMake(55,76)];
    [z closePath];
    z.usesEvenOddFillRule = YES;

    UIBezierPath *n = [UIBezierPath bezierPath];
    [n appendPath:[UIBezierPath bezierPathWithRect:CGRectMake(10,10,14,80)]];
    [n appendPath:[UIBezierPath bezierPathWithRect:CGRectMake(76,10,14,80)]];
    [n moveToPoint:CGPointMake(19,10)];
    [n addLineToPoint:CGPointMake(35,10)];
    [n addLineToPoint:CGPointMake(83,89)];
    [n addLineToPoint:CGPointMake(66,89)];
    [n closePath];
    for (NSValue *v in @[
      [NSValue valueWithCGRect:CGRectMake(2,5,31,8)],
      [NSValue valueWithCGRect:CGRectMake(3,88,31,9)],
      [NSValue valueWithCGRect:CGRectMake(67,5,31,8)],
      [NSValue valueWithCGRect:CGRectMake(67,88,31,9)]
    ]) [n appendPath:[UIBezierPath bezierPathWithRect:v.CGRectValue]];

    UIBezierPath *hat = [UIBezierPath bezierPath];
    [hat moveToPoint:CGPointMake(14,69)];
    [hat addCurveToPoint:CGPointMake(57,18)
           controlPoint1:CGPointMake(23,38)
           controlPoint2:CGPointMake(43,14)];
    [hat addCurveToPoint:CGPointMake(92,63)
           controlPoint1:CGPointMake(73,19)
           controlPoint2:CGPointMake(89,46)];
    [hat addQuadCurveToPoint:CGPointMake(73,77) controlPoint:CGPointMake(90,78)];
    [hat addQuadCurveToPoint:CGPointMake(21,78) controlPoint:CGPointMake(44,68)];
    [hat addQuadCurveToPoint:CGPointMake(4,34) controlPoint:CGPointMake(5,65)];
    [hat addQuadCurveToPoint:CGPointMake(28,52) controlPoint:CGPointMake(18,41)];
    [hat addLineToPoint:CGPointMake(14,69)];
    [hat closePath];

    UIColor *gold = [UIColor colorWithRed:0.70 green:0.43 blue:0.10 alpha:1];
    UIColor *jade = [UIColor colorWithRed:0.10 green:0.51 blue:0.35 alpha:1];
    UIColor *green = [UIColor colorWithRed:0.10 green:0.56 blue:0.23 alpha:1];
    StrataNxPaintLogoPath(z,CGRectMake(x+width*(3.0/74.0),y+height*(12.0/43.0),
                                       width*(32.0/74.0),height*(30.0/43.0)),gold);
    StrataNxPaintLogoPath(n,CGRectMake(x+width*(39.0/74.0),y+height*(12.0/43.0),
                                       width*(32.0/74.0),height*(30.0/43.0)),jade);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx,x-width/74.0,y);
    CGContextRotateCTM(ctx,(CGFloat)(-M_PI/18.0));
    StrataNxPaintLogoPath(hat,CGRectMake(0,0,width*(30.0/74.0),
                                            height*(19.0/43.0)),green);
    CGContextRestoreGState(ctx);
}

// Crop each complete, prepared photo panel by clipping its original image
// draw. No duplicate decoded image, temporary bitmap, or per-touch drawing.
static void StrataNxDrawWidePanel(UIImage *image, CGRect frame, CGRect source) {
    CGContextRef ctx=UIGraphicsGetCurrentContext();
    CGContextSaveGState(ctx);
    CGContextClipToRect(ctx,StrataNxMapNormalizedRect(frame,source));
    [image drawInRect:frame];
    CGContextRestoreGState(ctx);
}
static UIColor *StrataNxArtworkBacking(UIImage *image, BOOL dark, UIColor *tint) {
    if ([objc_getAssociatedObject(image,&ZNSwitchPearlPhotoKey) boolValue]) return StrataNxBuiltShell(NO);
    if (!StrataNxIsThemeImage(image)) return StrataNxBuiltShell(dark);
    CGFloat red = 0, green = 0, blue = 0;
    [tint getRed:&red green:&green blue:&blue alpha:NULL];
    return [UIColor colorWithRed:.025 + red*.30 green:.025 + green*.30 blue:.025 + blue*.30 alpha:1];
}

// A single uninterrupted fill per panel. Photo corner gutters and the
// hard-edged repair rectangles are intentionally not composited in landscape.
// Original photographs remain bundled for portrait and reference use.
static void ZNDrawSquareShellGradient(CGRect rect, UIColor *top, UIColor *bottom) {
    if (CGRectIsEmpty(rect)) return;
    StrataNxBuiltGradient([UIBezierPath bezierPathWithRect:rect],top,bottom);
}
static BOOL ZNHasWorldShell(UIImage *image) {
    return [objc_getAssociatedObject(image,&ZNGameWorldArtworkKey) boolValue];
}
static void ZNDrawSquareCenter(CGRect rect, UIImage *image, BOOL dark, UIColor *tint) {
    BOOL neon=[objc_getAssociatedObject(image,&ZNSwitchNeonPhotoKey) boolValue];
    BOOL world=ZNHasWorldShell(image);
    UIColor *top,*bottom;
    if (world) {
        top=StrataNxArtworkBacking(image,dark,tint);
        bottom=[top colorWithAlphaComponent:1];
    } else if (neon || (dark && !tint)) {
        top=[UIColor colorWithWhite:neon?.18:.12 alpha:1];
        bottom=[UIColor colorWithWhite:neon?.105:.035 alpha:1];
    } else {
        top=[UIColor colorWithWhite:.99 alpha:1];
        bottom=[UIColor colorWithWhite:.89 alpha:1];
    }
    ZNDrawSquareShellGradient(rect,top,bottom);
}
static void ZNDrawSquarePlainShell(CGRect bounds, CGRect center, UIImage *image, BOOL dark, UIColor *tint) {
    BOOL neon=[objc_getAssociatedObject(image,&ZNSwitchNeonPhotoKey) boolValue];
    BOOL graphite=dark && !tint;
    UIColor *lt=neon?[UIColor colorWithRed:.05 green:.82 blue:.94 alpha:1]:[UIColor colorWithWhite:graphite?.12:.99 alpha:1];
    UIColor *lb=neon?[UIColor colorWithRed:0 green:.68 blue:.82 alpha:1]:[UIColor colorWithWhite:graphite?.035:.88 alpha:1];
    UIColor *rt=neon?[UIColor colorWithRed:1 green:.36 blue:.33 alpha:1]:lt;
    UIColor *rb=neon?[UIColor colorWithRed:.91 green:.20 blue:.21 alpha:1]:lb;
    CGRect left=CGRectMake(CGRectGetMinX(bounds),CGRectGetMinY(bounds),CGRectGetMinX(center)-CGRectGetMinX(bounds),bounds.size.height);
    CGRect right=CGRectMake(CGRectGetMaxX(center),CGRectGetMinY(bounds),CGRectGetMaxX(bounds)-CGRectGetMaxX(center),bounds.size.height);
    ZNDrawSquareCenter(bounds,image,dark,tint);
    ZNDrawSquareShellGradient(left,lt,lb);
    ZNDrawSquareShellGradient(right,rt,rb);
    // Continuous subtle vertical seams, not overlapping corner patches.
    [[UIColor colorWithWhite:0 alpha:.24] setFill];
    UIRectFill(CGRectMake(CGRectGetMinX(center),CGRectGetMinY(bounds),1,bounds.size.height));
    UIRectFill(CGRectMake(CGRectGetMaxX(center)-1,CGRectGetMinY(bounds),1,bounds.size.height));
}
static void ZNDrawLandscapeReferenceArtwork(UIImage *image, CGRect bounds, BOOL dark, UIColor *tint) {
    CGContextRef ctx=UIGraphicsGetCurrentContext();
    if (!ctx || !image) return;
    CGContextSaveGState(ctx);
    CGContextClipToRect(ctx,bounds);
    CGRect art=ZNLandscapeReferenceFrame(bounds);
    CGFloat w=bounds.size.width,h=bounds.size.height;
    if (ZNHasWorldShell(image)) {
        [image drawInRect:art];
    } else {
        CGFloat seam=CGRectGetMinX(art)+art.size.width*.255;
        CGRect center=CGRectMake(seam,bounds.origin.y,CGRectGetMaxX(bounds)-seam-(seam-bounds.origin.x),h);
        ZNDrawSquarePlainShell(bounds,center,image,dark,tint);
    }
    CGRect game=ZNLandscapeReferenceDisplay(bounds);
    CGRect bezel=CGRectInset(game,-w*.004,-h*.035);
    [UIColor.blackColor setFill]; UIRectFill(bezel);
    StrataNxDrawZNBrand(art,NO);
    CGContextRestoreGState(ctx);
}

static void StrataNxDrawWideArtwork(UIImage *image, CGRect bounds, BOOL dark, UIColor *tint) {
    [StrataNxArtworkBacking(image,dark,tint) setFill];
    UIRectFill(bounds);
    BOOL portrait=bounds.size.height>=bounds.size.width;
    CGContextRef ctx=UIGraphicsGetCurrentContext();
    if (portrait) {
        CGRect art=StrataNxArtworkFrame(bounds,image);
        if (StrataNxIsThemeImage(image))
            StrataNxDrawWidePanel(image, art, CGRectMake(0,0,1,.065));
        // Keep the entire corrected lower panel; discard the Classic bezel.
        CGContextSaveGState(ctx);
        CGContextClipToRect(ctx,StrataNxMapNormalizedRect(art,CGRectMake(0,.435,1,.565)));
        CGRect body=StrataNxArtRect(art,CGRectMake(.025,.015,.950,.970));
        if (!StrataNxIsBuiltinImage(image))
            [[UIBezierPath bezierPathWithRoundedRect:body cornerRadius:MIN(body.size.width,body.size.height)*.055] addClip];
        [image drawInRect:art];
        if (!StrataNxIsBuiltinImage(image) && !StrataNxIsPreparedPhoto(image))
            StrataNxDrawRearrangedArtwork(image,art,NO,dark);
        CGContextRestoreGState(ctx);
        StrataNxDrawZNBrand(art,YES);
    } else {
        StrataNxWideGeometry l=StrataNxWideLayout(bounds,image);
        CGRect center=CGRectMake(CGRectGetMinX(l.display),bounds.origin.y,l.display.size.width,bounds.size.height);
        if (ZNHasWorldShell(image)) {
            // Keep the complete themed side panels; the central footer is
            // continuous and the animated buttons have their own layers.
            ZNDrawSquareCenter(center,image,dark,tint);
            StrataNxDrawWidePanel(image,l.leftFrame,l.leftSource);
            StrataNxDrawWidePanel(image,l.rightFrame,l.rightSource);
        } else {
            ZNDrawSquarePlainShell(bounds,center,image,dark,tint);
        }
        [UIColor.blackColor setFill]; UIRectFill(l.display);
        ZNPaintPerformanceBlackBar(bounds,image,YES);
        // Keep the brand in the lower-left corner, outside the stick target.
        CGRect brandArt=CGRectMake(bounds.origin.x+bounds.size.width*.025-bounds.size.width*.82*.09,
                                   bounds.origin.y+bounds.size.height*.90-bounds.size.height*.8*.758,
                                   bounds.size.width*.82,bounds.size.height*.8);
        StrataNxDrawZNBrand(brandArt,NO);
    }
}

// Keep the original photo path for the two legacy finishes.
BOOL StrataNxPhotoSkinsBundled(void) {
#if __has_include("StrataNxPhotoData.h")
    return YES;
#else
    return NO;
#endif
}

static NSCache<NSString *, UIImage *> *StrataNxSkinPreviewCache(void) {
    static NSCache<NSString *, UIImage *> *previewCache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        previewCache = [NSCache new];
        // Settings previews are disposable; keep their worst-case footprint
        // small because the guest may be running while Settings is opened.
        previewCache.countLimit = 8;
        previewCache.totalCostLimit = 2 * 1024 * 1024;
    });
    return previewCache;
}

void StrataNxTrimSkinPreviewCache(void) {
    [StrataNxSkinPreviewCache() removeAllObjects];
}

UIImage *StrataNxSkinPreviewImageForTheme(BOOL portrait, BOOL dark, NSString *mode, NSString *identifier) {
    BOOL wide=[mode isEqualToString:@"wide"];
    NSCache<NSString *, UIImage *> *previewCache = StrataNxSkinPreviewCache();
    NSString *key = [NSString stringWithFormat:@"%@-%@-%@-%@", identifier,
                     portrait ? @"portrait" : @"landscape",
                     dark ? @"amoled" : @"pearl",wide ? @"wide" : @"classic"];
    // Re-evaluate the cache budget on demand. Do not retain a gallery of
    // previews while the device is already under memory pressure.
    size_t available = os_proc_available_memory();
    BOOL constrained = available > 0 && available < 768ULL * 1024 * 1024;
    previewCache.countLimit = constrained ? 4 : 8;
    previewCache.totalCostLimit = constrained ? 1 * 1024 * 1024 : 2 * 1024 * 1024;
    if (constrained) [previewCache removeAllObjects];

    UIImage *cached = [previewCache objectForKey:key];
    if (cached) return cached;

    BOOL buttonDark=dark;
    BOOL shellDark=ZNUsesAMOLEDShell(identifier,buttonDark);
    // Every preview uses a blank shell and the same global button painter
    // as gameplay; no baked Pearl/AMOLED keys can bleed through.
    BOOL overlayKeys=YES;
    UIImage *source = StrataNxLoadThemeArtwork(identifier, portrait, YES, NO, NO)
        ?: StrataNxBuiltinArtwork(portrait,shellDark,NO);
    if (!source) return nil;
    CGSize size = !portrait ? CGSizeMake(852,393) : (wide ? CGSizeMake(393,852) : source.size);
    // Keep Settings snapshots at one-third resolution: the real native
    // skins still render at full source resolution for gameplay.
    CGFloat previewScale=wide ? .7 : 1.0/3.0;
    CGSize previewSize = CGSizeMake(MAX(1,round(size.width*previewScale)),
                                    MAX(1,round(size.height*previewScale)));
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.opaque = YES;
    format.scale = 1;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:previewSize format:format];
    UIImage *result = [renderer imageWithActions:^(__unused UIGraphicsImageRendererContext *r) {
        CGRect art = CGRectMake(0,0,size.width,size.height);
        [StrataNxBuiltShell(shellDark) setFill];
        UIRectFill(art);
        CGContextRef ctx=UIGraphicsGetCurrentContext();
        if (!ctx) return;
        CGContextSaveGState(ctx);
        CGContextScaleCTM(ctx,previewSize.width/size.width,
                          previewSize.height/size.height);
        if (!portrait) {
            if (wide) StrataNxDrawWideArtwork(source,art,shellDark,StrataNxCustomThemeColor(identifier));
            else ZNDrawLandscapeReferenceArtwork(source,art,shellDark,StrataNxCustomThemeColor(identifier));
            ZNPaintPerformanceBlackBar(art,source,wide);
            if (overlayKeys) ZNDrawControllerPreview(art,source,wide,buttonDark);
            CGContextRestoreGState(ctx);
            return;
        }
        if (wide) {
            StrataNxDrawWideArtwork(source,art,shellDark,StrataNxCustomThemeColor(identifier));
            [UIColor.blackColor setFill];
            UIRectFill(StrataNxDisplayRect(art,source,YES));
            if (overlayKeys) ZNDrawControllerPreview(art,source,YES,buttonDark);
            CGContextRestoreGState(ctx);
            return;
        }
        if (!StrataNxIsBuiltinImage(source)) {
            CGRect body=StrataNxArtRect(art,
                 portrait ? CGRectMake(0.025,0.015,0.950,0.970)
                          : CGRectMake(0.052,0.100,0.896,0.790));
            [[UIBezierPath bezierPathWithRoundedRect:body
                    cornerRadius:MIN(body.size.width,body.size.height)*
                                       (portrait?0.055:0.135)] addClip];
        }
        [source drawInRect:art];
        // Prepared photos already contain the final individual controls.
        if (!StrataNxIsBuiltinImage(source) && !StrataNxIsPreparedPhoto(source))
            StrataNxDrawRearrangedArtwork(source,art,!portrait,shellDark);
        CGRect aperture = StrataNxArtworkAperture(art, source);
        if (!StrataNxIsThemeImage(source))
            StrataNxPaintDisplaySurround(aperture,StrataNxFullGameRect(aperture),shellDark);
        StrataNxDrawZNBrand(art,portrait);
        ZNPaintPerformanceBlackBar(art,source,wide);
        if (overlayKeys) ZNDrawControllerPreview(art,source,wide,buttonDark);
        CGContextRestoreGState(ctx);
    }];
    if (result && !constrained) [previewCache setObject:result forKey:key
        cost:(NSUInteger)(result.size.width*result.size.height*4)];
    return result;
}
- (void)drawRect:(CGRect)rect {
    if (self.fullScreenMode) return; // leave the edge-to-edge game and native controls unobstructed
    UIView *parent = self.superview;
    if (!parent || CGRectIsEmpty(self.bounds)) return;
    UIView *picture = nil;
    for (UIView *child in parent.subviews) {
        if ([NSStringFromClass(child.class) isEqualToString:@"DmGameView"]) { picture = child; break; }
    }
    if (!picture || picture.hidden) return;

    CGRect bounds = self.bounds;
    CGRect game = CGRectIntersection(bounds, picture.frame);
    if (CGRectIsEmpty(game)) return;
    BOOL portrait = bounds.size.height > bounds.size.width;
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;

    // The skin and Metal view share the same maximum-width 16:9 opening.
    // Keep the full native image visible in both orientations.
    UIImage *artwork = portrait ? self.portraitArtwork : self.landscapeArtwork;
    CGRect aperture = artwork ? StrataNxArtworkAperture(bounds, artwork) : game;
    BOOL wide=StrataNxIsWideSkin(self);
    CGRect opening = artwork ? ZNCustomGameDisplay(self, StrataNxDisplayRect(bounds,artwork,wide)) : game;
    if (CGRectIsNull(opening) || CGRectIsEmpty(opening)) return;
    CGContextSaveGState(ctx);
    CGContextAddRect(ctx, bounds);
    // Use the exact measured aperture for photo skins, without shrinking
    // the live picture or painting a dark line inside the opening.
    // The same fitted rectangle is used by the full-image game layout.
    CGContextAddRect(ctx, artwork ? opening : CGRectInset(opening, 0.35, 0.35));
    CGContextEOClip(ctx);
    if (artwork) {
        // Cover even transparent parts of imported PNGs so the extra-wide
        // Metal drawable cannot leak around the handheld artwork.
        CGContextSetFillColorWithColor(ctx, StrataNxArtworkBacking(artwork,self.darkTheme,self.customThemeTint).CGColor);
        CGContextFillRect(ctx, bounds);
    }

    // A physical pad may hide the baked controls without changing the game aperture.
    // Keep the real NxNative menu's transparent hit target and draw its gear in the same footer.
    if (artwork && self.znControlsHidden && self.znSprites.count==0) {
        if (!portrait) {
            if (wide) StrataNxDrawWideArtwork(artwork,bounds,self.darkTheme,self.customThemeTint);
            else ZNDrawLandscapeReferenceArtwork(artwork,bounds,self.darkTheme,self.customThemeTint);
        } else {
        BOOL switchPlate = [self.themeIdentifier isEqualToString:@"switch-neon"] || [self.themeIdentifier isEqualToString:@"switch-blue-red"];
        BOOL blueRedPlate = [self.themeIdentifier isEqualToString:@"switch-blue-red"];
        UIColor *base = switchPlate ? [UIColor colorWithWhite:.055 alpha:1] : StrataNxArtworkBacking(artwork,self.darkTheme,self.customThemeTint);
        [base setFill]; UIRectFill(bounds);
        if (switchPlate) {
            CGRect left=CGRectMake(0,portrait?CGRectGetMaxY(opening):0,portrait?bounds.size.width*.49:MAX(0,CGRectGetMinX(opening)),portrait?MAX(0,bounds.size.height-CGRectGetMaxY(opening)):bounds.size.height);
            CGRect right=CGRectMake(portrait?bounds.size.width*.51:CGRectGetMaxX(opening),portrait?CGRectGetMaxY(opening):0,portrait?bounds.size.width*.49:MAX(0,bounds.size.width-CGRectGetMaxX(opening)),portrait?MAX(0,bounds.size.height-CGRectGetMaxY(opening)):bounds.size.height);
            [(blueRedPlate ? [UIColor colorWithRed:.18 green:.40 blue:.95 alpha:1] : [UIColor colorWithRed:0 green:.72 blue:.85 alpha:1]) setFill]; UIRectFill(left);
            [(blueRedPlate ? [UIColor colorWithRed:.92 green:.12 blue:.16 alpha:1] : [UIColor colorWithRed:.95 green:.25 blue:.23 alpha:1]) setFill]; UIRectFill(right);
        }
        }
        CGRect footer=StrataNxControlFrame(bounds,artwork,wide,.5);
        CGPoint gear=StrataArtGearCentre(!portrait);
        CGPoint center=CGPointMake(footer.origin.x+footer.size.width*gear.x,footer.origin.y+footer.size.height*gear.y);
        CGFloat radius=MAX(20,MIN(footer.size.width*(portrait?.055:.032),footer.size.height*(portrait?.035:.052)));
        CGRect circle=CGRectMake(center.x-radius*.75,center.y-radius*.75,radius*1.5,radius*1.5);
        [[UIColor colorWithWhite:self.buttonDark?.12:.92 alpha:1] setFill];
        [[UIBezierPath bezierPathWithOvalInRect:circle] fill];
        UIImage *symbol=[[UIImage systemImageNamed:@"gearshape.fill"] imageWithTintColor:UIColor.systemBlueColor renderingMode:UIImageRenderingModeAlwaysOriginal];
        [symbol drawInRect:CGRectInset(circle,radius*.34,radius*.34)];
        ZNPaintPerformanceBlackBar(bounds,artwork,wide);
        CGContextRestoreGState(ctx);
        return;
    }
    if (artwork && !portrait) {
        if (wide) StrataNxDrawWideArtwork(artwork,bounds,self.darkTheme,self.customThemeTint);
        else ZNDrawLandscapeReferenceArtwork(artwork,bounds,self.darkTheme,self.customThemeTint);
        [self drawCustomSkinLayersPortrait:NO artworkFrame:ZNLandscapeReferenceFrame(bounds)];
        ZNPaintPerformanceBlackBar(bounds,artwork,wide);
        CGContextRestoreGState(ctx);
        return;
    }
    if (artwork && wide) {
        StrataNxDrawWideArtwork(artwork,bounds,self.darkTheme,self.customThemeTint);
        CGRect artFrame = StrataNxArtworkFrame(bounds,artwork);
        [self drawCustomSkinLayersPortrait:portrait artworkFrame:artFrame];
        CGContextRestoreGState(ctx);
        return;
    }

    NSArray *colors = portrait
        ? @[
            (__bridge id)[UIColor colorWithWhite:0.98 alpha:1].CGColor,
            (__bridge id)[UIColor colorWithWhite:0.94 alpha:1].CGColor,
            (__bridge id)[UIColor colorWithWhite:0.85 alpha:1].CGColor
          ]
        : @[
            (__bridge id)[UIColor colorWithRed:0.20 green:0.72 blue:0.82 alpha:1].CGColor,
            (__bridge id)[UIColor colorWithRed:0.20 green:0.72 blue:0.82 alpha:1].CGColor,
            (__bridge id)[UIColor colorWithRed:0.95 green:0.13 blue:0.13 alpha:1].CGColor,
            (__bridge id)[UIColor colorWithRed:0.95 green:0.13 blue:0.13 alpha:1].CGColor
          ];
    CGFloat stopsPortrait[] = {0.0, 0.48, 1.0};
    CGFloat stopsLandscape[] = {0.0, 0.49, 0.51, 1.0};
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGGradientRef grad = CGGradientCreateWithColors(space, (__bridge CFArrayRef)colors, portrait ? stopsPortrait : stopsLandscape);
    if ((portrait && self.portraitArtwork) || (!portrait && self.landscapeArtwork)) {
        // Exact imported white-shell artwork. The imported PNG has a transparent
        // aperture, and the clip above also protects ALL live game pixels.
        // This is only visual: no game aspect ratio or DmGamepad input changes.
        UIImage *image = portrait ? self.portraitArtwork : self.landscapeArtwork;
        CGRect art = StrataNxArtworkFrame(bounds, image);
        // JPG skins have opaque BLACK gutters around the rounded white shell
        // that survive aspect-fill. Clip those gutters away; the white opaque
        // backing painted above remains, so landscape has no black exterior.
        CGRect body = StrataNxArtRect(
            art, portrait ? CGRectMake(0.025,0.015,0.950,0.970)
                          : CGRectMake(0.052,0.100,0.896,0.790));
        CGFloat radius = MIN(body.size.width,body.size.height) *
                         (portrait ? 0.055 : 0.135);
        CGContextSaveGState(ctx);
        BOOL builtIn = StrataNxIsBuiltinImage(image);
        if (!builtIn) {
            // Legacy imported JPG geometry retained for backward compatibility.
            [[UIBezierPath bezierPathWithRoundedRect:body cornerRadius:radius] addClip];
        }
        [image drawInRect:art];
        if (!builtIn && !StrataNxIsPreparedPhoto(image)) {
            // Only legacy unprepared artwork needs runtime rearrangement.
            StrataNxDrawRearrangedArtwork(image,art,!portrait,self.darkTheme);
        }
        // Match the original display rim with the actual 16:9 picture.
        // Cover the old black screen's excess height with the shell colour.
        if (!StrataNxIsThemeImage(image))
            StrataNxPaintDisplaySurround(aperture,opening,self.darkTheme);
        // Built-ins are already laid out with Look above ABXY. Do not
        // repaint white crop patches over the dark shell.
        StrataNxDrawZNBrand(art,portrait);
        [self drawCustomSkinLayersPortrait:portrait artworkFrame:art];
        ZNPaintPerformanceBlackBar(bounds,image,wide);
        CGContextRestoreGState(ctx);
    } else {
        if (grad) {
            CGContextDrawLinearGradient(ctx, grad,
                portrait ? CGPointMake(CGRectGetMidX(bounds), CGRectGetMinY(bounds)) : CGPointMake(CGRectGetMinX(bounds), CGRectGetMidY(bounds)),
                portrait ? CGPointMake(CGRectGetMidX(bounds), CGRectGetMaxY(bounds)) : CGPointMake(CGRectGetMaxX(bounds), CGRectGetMidY(bounds)), 0);
        }
        if (portrait) StrataNxDrawPortraitHandheld(bounds, game);
    }
    if (grad) CGGradientRelease(grad);
    CGColorSpaceRelease(space);
    // Cached GPU layers now provide premium button/analog feedback; the
    // large imported skin bitmap is NEVER redrawn because of touch motion.
    CGContextRestoreGState(ctx);

    // The photo artwork already contains its own physical screen rim.
    // Do not overlay another dark stroke on top of the live game aperture.
    if (artwork) return;
    CGRect displayEdge = game;
    CGContextSaveGState(ctx);
    CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:0.06 alpha:0.88].CGColor);
    CGContextSetLineWidth(ctx, 3.0);
    CGContextStrokeRect(ctx, CGRectInset(displayEdge, -0.5, -0.5));
    CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:1 alpha:0.38].CGColor);
    CGContextSetLineWidth(ctx, 1.0);
    CGContextStrokeRect(ctx, CGRectInset(displayEdge, -2.0, -2.0));
    CGContextRestoreGState(ctx);
}
@end

static UIView *StrataFindNxPadHost(UIView *view, NSUInteger depth) {
    if (!view || depth > 6) return nil;
    BOOL game = NO, pad = NO;
    for (UIView *child in view.subviews) {
        NSString *name = NSStringFromClass(child.class);
        game |= [name isEqualToString:@"DmGameView"];
        pad |= [name isEqualToString:@"DmGamepad"];
    }
    if (game && pad) return view;
    for (UIView *child in view.subviews) {
        UIView *found = StrataFindNxPadHost(child, depth + 1);
        if (found) return found;
    }
    return nil;
}

// The skin's black screen opening is not the default NxNative picture frame.
// Apply the full native 16:9 game picture inside the measured opening AFTER
// DmRootVC lays out the scene; do not change render scale or Metal resources.
static char StrataNxSkinRootGroupKey;
static void (*StrataNxOriginalRootDidLayout)(id, SEL) = NULL;

static UIView *StrataNxChildOfClass(UIView *host, NSString *name) {
    for (UIView *v in host.subviews) if ([NSStringFromClass(v.class) isEqualToString:name]) return v;
    return nil;
}

static const NSInteger StrataNxSkinMenuButtonTag = 877145;
static void StrataNxUpdateGameMenuButton(UIView *pad) {
    UIView *skin = [pad.superview viewWithTag:StrataNxSkinViewTag];
    if (![skin isKindOfClass:StrataNxSkinView.class]) return;
    BOOL portrait = pad.bounds.size.height > pad.bounds.size.width;
    UIImage *image = portrait ? ((StrataNxSkinView *)skin).portraitArtwork
                              : ((StrataNxSkinView *)skin).landscapeArtwork;
    UIButton *nativeMenu = nil;
    for (UIView *candidate in pad.subviews)
        if ([NSStringFromClass(candidate.class) isEqualToString:@"DmMenuButton"]) {
            nativeMenu = (UIButton *)candidate; break;
        }
    if (!nativeMenu) return;
    UIButton *artMenu = (UIButton *)[pad viewWithTag:StrataNxSkinMenuButtonTag];
    if (!image) {
        artMenu.hidden = YES;
        nativeMenu.userInteractionEnabled = YES;
        [(StrataNxSkinView *)skin znBindGear:nativeMenu];
        return;
    }
    if (!artMenu) {
        artMenu = [UIButton buttonWithType:UIButtonTypeCustom];
        artMenu.tag = StrataNxSkinMenuButtonTag;
        artMenu.accessibilityLabel = @"NxNative game menu";
        artMenu.backgroundColor = UIColor.clearColor;
        artMenu.showsMenuAsPrimaryAction = YES;
        // Preserve NxNative's actual menu actions and reset on open.
        __weak UIView *weakPad = pad;
        [artMenu addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
            UIView *livePad = weakPad;
            if (livePad && [livePad respondsToSelector:@selector(reset)])
                ((void (*)(id, SEL))[livePad methodForSelector:@selector(reset)])(livePad,@selector(reset));
        }] forControlEvents:UIControlEventMenuActionTriggered];
        [pad addSubview:artMenu];
    }
    artMenu.menu = nativeMenu.menu;
    [(StrataNxSkinView *)skin znBindGear:artMenu];
    artMenu.hidden = NO;
    nativeMenu.userInteractionEnabled = NO;
    CGRect r = StrataNxArtworkFrameInPad(pad,image);
    CGPoint icon = StrataArtGearCentre(!portrait);
    CGPoint centre = CGPointMake(CGRectGetMinX(r)+r.size.width*icon.x,
                                  CGRectGetMinY(r)+r.size.height*icon.y);
    CGFloat radius = MAX(20,MIN(r.size.width*(portrait?0.055:0.032),
                                r.size.height*(portrait?0.035:0.052)));
    artMenu.frame = CGRectMake(centre.x-radius,centre.y-radius,radius*2,radius*2);
}

#include "ZNCompactPerformanceHUD.h"

static void StrataNxFitGameToImportedArt(UIViewController *root) {
    NSString *group = objc_getAssociatedObject(root, &StrataNxSkinRootGroupKey);
    UIView *host = root.view;
    if ([objc_getAssociatedObject(root,&ZNNxEdgeToEdgeRootKey) boolValue]) {
        // Controller-only: no skin/feedback view, no virtual pad input, no HUD.
        // The guest's physical-controller callbacks remain installed on the
        // retained DmGamepad instance. A three-finger window tap opens ZN.
        UIView *game=StrataNxChildOfClass(host,@"DmGameView");
        UIView *pad=StrataNxChildOfClass(host,@"DmGamepad");
        if (!game || !pad || game.superview!=host || CGRectIsEmpty(host.bounds)) return;
        host.clipsToBounds=YES;
        game.clipsToBounds=YES;
        // Aspect-fill with ONE uniform scale. Keep the native drawable size
        // and crop the overflow through the host view; never stretch X/Y apart.
        CGSize nativeSize=game.bounds.size;
        if (nativeSize.width<=0 || nativeSize.height<=0 ||
            host.bounds.size.width<=0 || host.bounds.size.height<=0) return;
        CGFloat sx=host.bounds.size.width/nativeSize.width;
        CGFloat sy=host.bounds.size.height/nativeSize.height;
        CGFloat scale=MAX(sx,sy);
        if (!isfinite(scale) || scale<=0) return;
        CGAffineTransform t=CGAffineTransformMakeScale(scale,scale);
        CGPoint c=CGPointMake(CGRectGetMidX(host.bounds),CGRectGetMidY(host.bounds));
        CGRect visible=CGRectMake(c.x-nativeSize.width*scale/2,
                                  c.y-nativeSize.height*scale/2,
                                  nativeSize.width*scale,nativeSize.height*scale);
        [UIView performWithoutAnimation:^{
            if (!CGPointEqualToPoint(game.center,c)) game.center=c;
            if (!CGAffineTransformEqualToTransform(game.transform,t)) game.transform=t;
        }];
        if (!objc_getAssociatedObject(pad,&ZNNxEdgePadPreparedKey)) {
            objc_setAssociatedObject(pad,&ZNNxEdgePadPreparedKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            // Reset only virtual touches; retain the real controller engine.
            if ([pad respondsToSelector:@selector(reset)])
                ((void (*)(id,SEL))[pad methodForSelector:@selector(reset)])(pad,@selector(reset));
            if ([game.layer respondsToSelector:NSSelectorFromString(@"setDeveloperHUDProperties:")]) {
                @try { [game.layer setValue:@{@"mode":@"disabled"} forKey:@"developerHUDProperties"]; }
                @catch (__unused NSException *e) {}
            }
            NSLog(@"[ZN][Edge] native drawable view %@, host %@, scale %.3f/%.3f",NSStringFromCGRect(visible),NSStringFromCGRect(host.bounds),t.a,t.d);
        }
        if (host.window) objc_setAssociatedObject(host.window,NSSelectorFromString(@"znEdgeToEdgeControllerOnly"),@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        pad.hidden=YES;
        pad.userInteractionEnabled=NO;
        [[host viewWithTag:877146] removeFromSuperview];
        [[host viewWithTag:877147] removeFromSuperview];
        @try {
            UILabel *fps=[root valueForKey:@"fps"];
            if ([fps isKindOfClass:UILabel.class]) fps.hidden=YES;
        } @catch (__unused NSException *e) {}
        return;
    }
    if (!StrataNxSkinIsEnabled(group)) { [[host viewWithTag:877146] removeFromSuperview]; return; }
    if ([objc_getAssociatedObject(root,&StrataNxFullScreenRootKey) boolValue]) {
        // Full Screen preserves the original 16:9 viewport and native controls.
        UIView *game=StrataNxChildOfClass(host,@"DmGameView");
        UIView *pad=StrataNxChildOfClass(host,@"DmGamepad");
        if (!game || !pad || game.superview!=host) return;
        StrataNxSkinView *feedback=(StrataNxSkinView *)[host viewWithTag:StrataNxSkinViewTag];
        if ([feedback isKindOfClass:StrataNxSkinView.class]) for (UIView *child in pad.subviews) {
            if ([child isKindOfClass:UIControl.class] && [NSStringFromClass(child.class) isEqualToString:@"DmMenuButton"]) {
                [feedback znBindGear:(UIControl *)child]; break;
            }
        }
        CGRect picture=StrataNxFullGameRect(host.bounds);
        if (!CGRectIsNull(picture) && !CGRectIsEmpty(picture)) {
            game.clipsToBounds=YES;
             if (!CGRectEqualToRect(game.frame,picture)) game.frame=picture;
            @try {
                id controls=[pad valueForKey:@"controls"];
                if ([controls isKindOfClass:CALayer.class])
                    ((CALayer *)controls).opacity=[objc_getAssociatedObject(pad,&ZNRealControllerHiddenKey) boolValue] ? 0 : .65;
                UILabel *fps=[root valueForKey:@"fps"];
                if ([fps isKindOfClass:UILabel.class] && !fps.hidden) {
                    fps.frame=CGRectMake(CGRectGetMinX(picture)+5,CGRectGetMinY(picture)+5,64,22);
                }
            } @catch (__unused NSException *e) {}
            ZNLayoutCompactPerformanceHUD(root, feedback, nil, picture);
        }
        return;
    }
    UIView *skinView = [host viewWithTag:StrataNxSkinViewTag];
    if (![skinView isKindOfClass:StrataNxSkinView.class]) { [[host viewWithTag:877146] removeFromSuperview]; return; }
    StrataNxSkinView *skin = (StrataNxSkinView *)skinView;
    BOOL portrait = host.bounds.size.height > host.bounds.size.width;
    UIImage *img = portrait ? skin.portraitArtwork : skin.landscapeArtwork;
    if (!img) {
        [[host viewWithTag:877146] removeFromSuperview];
        // The opposite orientation may have artwork while this one does not.
        // Restore the standard controls and menu; preserve the default picture.
        UIView *pad = StrataNxChildOfClass(host, @"DmGamepad");
        if (pad) {
            StrataNxKeepNativeInputButHideDrawing(pad);
            StrataNxUpdateGameMenuButton(pad);
        }
        return;
    }
    UIView *game = StrataNxChildOfClass(host, @"DmGameView");
    UIView *pad = StrataNxChildOfClass(host, @"DmGamepad");
    if (!game || game.superview != host || !pad) return;

    CGRect aperture = StrataNxArtworkAperture(host.bounds, img);
    CGRect hole = ZNCustomGameDisplay(skin, StrataNxDisplayRect(host.bounds,img,StrataNxIsWideSkin(skin)));
    // Preserve the complete native 16:9 image, rather than enlarging it until
    // the skin clips the hearts, map, HUD or other left/right game content.
    // The overlay replaces the unused height with the shell colour.
    // Never reparent DmGameView or modify its Metal renderer.
    if (CGRectIsNull(hole) || CGRectIsEmpty(hole) ||
        hole.size.width < 80 || hole.size.height < 50 ||
        game.frame.size.width <= 0 || game.frame.size.height <= 0) return;
    game.clipsToBounds = YES;
    if (!CGRectEqualToRect(game.frame, hole)) {
        game.frame = hole;
        [skin setNeedsDisplay];
        NSLog(@"[Strata][NxSkin] %@ full 16:9 picture %@ inside aperture %@",
              portrait ? @"portrait" : @"landscape",
              NSStringFromCGRect(hole), NSStringFromCGRect(aperture));
    }
    // Native CALayer visuals are hidden, not the UIKit gamepad hit targets.
    StrataNxKeepNativeInputButHideDrawing(pad);
    StrataNxUpdateGameMenuButton(pad);
    [skin znLayoutSprites];
    ZNLayoutCompactPerformanceHUD(root, skin, img, hole);
    @try {
        UILabel *fps = [root valueForKey:@"fps"];
        if ([fps isKindOfClass:UILabel.class] && !fps.hidden)
            fps.frame = CGRectMake(CGRectGetMinX(hole)+5,CGRectGetMinY(hole)+5,64,22);
    } @catch (__unused NSException *e) {}
}
static void StrataApplyNxGameOrientation(UIWindow *window, NSString *group);
static void StrataInstallNxSkin(UIWindow *window, NSString *group);

static UIInterfaceOrientationMask ZNNxRootOrientationMask(id root, SEL sel) {
    if (objc_getAssociatedObject(root,&ZNNxEdgeToEdgeRootKey) ||
        (ZNNxPendingEdgeGroup.length && [NSUserDefaults.lcGuestAppId.lowercaseString hasPrefix:@"org.nxnative"]))
        return UIInterfaceOrientationMaskLandscape;
    return ZNNxOriginalOrientationMask ? ZNNxOriginalOrientationMask(root,sel) : UIInterfaceOrientationMaskAllButUpsideDown;
}

static void StrataNxRootDidLayout(id root, SEL sel) {
    UIViewController *vc=(UIViewController *)root;
    // The root may appear after the bounded window retries (e.g. launcher).
    if (!objc_getAssociatedObject(root,&StrataNxSkinRootGroupKey) && ZNNxPendingEdgeGroup.length &&
        [NSUserDefaults.lcGuestAppId.lowercaseString hasPrefix:@"org.nxnative"] && vc.viewIfLoaded.window) {
        objc_setAssociatedObject(root,&StrataNxSkinRootGroupKey,ZNNxPendingEdgeGroup,OBJC_ASSOCIATION_COPY_NONATOMIC);
        objc_setAssociatedObject(root,&ZNNxEdgeToEdgeRootKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        StrataApplyNxGameOrientation(vc.view.window,ZNNxPendingEdgeGroup);
    }
    if ([objc_getAssociatedObject(root,&ZNNxEdgeToEdgeRootKey) boolValue]) {
        const char *rotation=getenv("DM_ROTATION");
        if (!rotation || strcmp(rotation,"landscape")) setenv("DM_ROTATION","landscape",1);
        // UIKit's frame setter is undefined while a view has a transform.
        // Restore identity before NxNative lays out, then reapply the fill.
        UIView *game=StrataNxChildOfClass(vc.view,@"DmGameView");
        if (game && !CGAffineTransformIsIdentity(game.transform))
            [UIView performWithoutAnimation:^{ game.transform=CGAffineTransformIdentity; }];
    }
    if (StrataNxOriginalRootDidLayout) StrataNxOriginalRootDidLayout(root,sel);
    NSString *skinGroup = objc_getAssociatedObject(root,&StrataNxSkinRootGroupKey);
    if (skinGroup.length && vc.viewIfLoaded.window) {
        StrataInstallNxSkin(vc.viewIfLoaded.window, skinGroup);
        StrataNxFitGameToImportedArt(vc);
    }
}
static UIViewController *StrataNxFindGameController(UIViewController *controller, NSUInteger depth) {
    if (!controller || depth > 12) return nil;
    for (Class cls = controller.class; cls; cls = class_getSuperclass(cls)) {
        if ([NSStringFromClass(cls) isEqualToString:@"DmRootVC"]) return controller;
    }
    UIViewController *presented = controller.presentedViewController;
    if (presented && !presented.isBeingDismissed) {
        UIViewController *game = StrataNxFindGameController(presented, depth+1);
        if (game) return game;
    }
    for (UIViewController *child in controller.childViewControllers) {
        UIViewController *game = StrataNxFindGameController(child,depth+1);
        if (game) return game;
    }
    return nil;
}

static void StrataNxHookRootLayout(UIViewController *root, NSString *group) {
    Class cls=NSClassFromString(@"DmRootVC");
    if (!cls || (root && ![root isKindOfClass:cls])) return;
    if (root) objc_setAssociatedObject(root, &StrataNxSkinRootGroupKey,group,OBJC_ASSOCIATION_COPY_NONATOMIC);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Method method = class_getInstanceMethod(cls,@selector(viewDidLayoutSubviews));
        if (method) {
            StrataNxOriginalRootDidLayout = (void *)method_getImplementation(method);
            if (!class_addMethod(cls,@selector(viewDidLayoutSubviews),(IMP)StrataNxRootDidLayout,method_getTypeEncoding(method)))
                method_setImplementation(method,(IMP)StrataNxRootDidLayout);
        }
        Method orientation=class_getInstanceMethod(cls,@selector(supportedInterfaceOrientations));
        if (orientation) {
            ZNNxOriginalOrientationMask=(void *)method_getImplementation(orientation);
            if (!class_addMethod(cls,@selector(supportedInterfaceOrientations),(IMP)ZNNxRootOrientationMask,method_getTypeEncoding(orientation)))
                method_setImplementation(orientation,(IMP)ZNNxRootOrientationMask);
        }
    });
}

static void StrataInstallNxSkin(UIWindow *window, NSString *group) {
    if (!window || window.isHidden || ![NSUserDefaults.lcGuestAppId.lowercaseString hasPrefix:@"org.nxnative"]) return;
    if (!group.length) return;
    NSUserDefaults *prefs = [[NSUserDefaults alloc] initWithSuiteName:group];
    NSString *mode=StrataNxDisplayMode(prefs);
    BOOL edgeToEdge=[mode isEqualToString:@"edge"];
    if (!edgeToEdge) ZNNxPendingEdgeGroup=nil;
    if (!edgeToEdge && !StrataNxSkinIsEnabled(group)) return;
    UIViewController *gameRoot=StrataNxFindGameController(window.rootViewController,0);
    if (edgeToEdge) {
        // Install the hook before the actual game/pad is constructed.
        ZNNxPendingEdgeGroup=[group copy];
        StrataNxHookRootLayout(gameRoot,group);
        if (!gameRoot) return;
        BOOL wasEdge=[objc_getAssociatedObject(gameRoot,&ZNNxEdgeToEdgeRootKey) boolValue];
        objc_setAssociatedObject(gameRoot,&ZNNxEdgeToEdgeRootKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(window,NSSelectorFromString(@"znEdgeToEdgeControllerOnly"),@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [[window.rootViewController.view viewWithTag:877147] removeFromSuperview];
        if (!wasEdge) [gameRoot.view setNeedsLayout];
        StrataNxFitGameToImportedArt(gameRoot);
        return;
    }
    // Observe DmRootVC layout before the pad exists; NxNative may create
    // DmGamepad after the window's bounded install retries have run.
    if (gameRoot) StrataNxHookRootLayout(gameRoot, group);
    UIView *host = StrataFindNxPadHost(window.rootViewController.view, 0);
    if (!host || [host viewWithTag:StrataNxSkinViewTag]) return;
    UIView *pad = nil;
    for (UIView *child in host.subviews) {
        if ([NSStringFromClass(child.class) isEqualToString:@"DmGamepad"]) { pad = child; break; }
    }
    if (!pad) return;
    if ([mode isEqualToString:@"full"]) {
        if (!gameRoot || [objc_getAssociatedObject(gameRoot,&StrataNxFullScreenRootKey) boolValue]) return;
        objc_setAssociatedObject(gameRoot,&StrataNxFullScreenRootKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
         StrataNxSkinView *feedback = [[StrataNxSkinView alloc] initWithFrame:host.bounds];
        feedback.fullScreenMode = YES;
        feedback.mappedPad = pad;
        feedback.sharedGroup = group;
        [feedback znLoadFeedback];
        feedback.buttonDark = [[prefs stringForKey:StrataNxSkinStyleKey] isEqualToString:@"amoled"];
        [feedback loadCustomSkinLayers];
        [feedback setDarkTheme:feedback.darkTheme];
        feedback.layer.zPosition = pad.layer.zPosition + 1; // feedback over native controls; no input interception
        UIView *gameView = StrataNxChildOfClass(host,@"DmGameView");
        if (gameView) [host insertSubview:feedback aboveSubview:gameView];
        else [host insertSubview:feedback belowSubview:pad];
        StrataNxHookPadVisualEvents(); // native positions and native touch mapping remain intact
        StrataNxHookRootLayout(gameRoot,group);
        [gameRoot.view setNeedsLayout];
        [gameRoot.view layoutIfNeeded];
        StrataNxFitGameToImportedArt(gameRoot);
        return;
    }
    StrataNxSkinView *skin = [[StrataNxSkinView alloc] initWithFrame:host.bounds];
    skin.mappedPad = pad;
    skin.sharedGroup = group;
    [skin znLoadFeedback];
    skin.buttonDark = [[prefs stringForKey:StrataNxSkinStyleKey] isEqualToString:@"amoled"];
    [skin loadCustomSkinLayers];
    [skin setDarkTheme:skin.darkTheme];
    // The same immutable preset drives drawing, hit testing and press layers.
    objc_setAssociatedObject(skin,&StrataNxWideSkinKey,@([mode isEqualToString:@"wide"]),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    // Keep only this orientation in the overlay. Rotation replaces it through
    // the same geometry path used for the display and touch mapping.
    BOOL portrait=host.bounds.size.height>host.bounds.size.width;
    BOOL hasArtwork=[skin artworkForPortrait:portrait]!=nil;
    if (hasArtwork) StrataEnableNxSkinTouchMapping(pad);
    // The shell must cover aspect-FILL side overscan while staying under
    // the active DmGamepad touch view. Never reparent DmGameView.
    UIView *gameView = StrataNxChildOfClass(host, @"DmGameView");
    if (gameView) [host insertSubview:skin aboveSubview:gameView];
    else [host insertSubview:skin belowSubview:pad];
    if (hasArtwork) {
        StrataNxKeepNativeInputButHideDrawing(pad);
        if (gameRoot) {
            StrataNxHookRootLayout(gameRoot, group);
            [gameRoot.view setNeedsLayout];
            [gameRoot.view layoutIfNeeded];
            StrataNxFitGameToImportedArt(gameRoot);
        } else {
            NSLog(@"[Strata][NxSkin] DmRootVC not found; leaving native picture size unchanged");
        }
    }
    [skin znLayoutSprites];
    [skin setNeedsDisplay];
    NSLog(@"[Strata][NxSkin] built-in %@ %@ loaded=%@; other orientation loaded on demand",
          skin.buttonDark ? @"AMOLED Dark" : @"Pearl Light",
          portrait ? @"portrait" : @"landscape",hasArtwork ? @"YES" : @"NO");
}

// Apply the PER-APP Orientation Lock selected in App Settings or the
// Switchboard Rotation shortcut. This is read directly from the guest's
// LCAppInfo.plist (NSUserDefaults.guestAppInfo), not from a global preference.
// Values: 0 = Disabled / system default, 1 = Landscape, 2 = Portrait.
// Do not rotate the launcher or interfere with another game's preference.
static void StrataApplyNxGameOrientation(UIWindow *window, NSString *group) {
    if (!window || !window.windowScene || !group.length) return;
    if (![NSUserDefaults.lcGuestAppId.lowercaseString hasPrefix:@"org.nxnative"]) return;
    // The guest can be nested in a LiveContainer hosting controller.
    // Looking only at the window's immediate root missed those launches.
    UIViewController *root = StrataNxFindGameController(window.rootViewController, 0);
    if (!root) return;

    // LCAppModel.uiOrientationLock writes LCOrientationLock into the app's
    // LCAppInfo.plist. LCBootstrap loads that exact plist for the current guest.
    // Therefore Settings Picker and Rotation shortcut always agree, even
    // when multiple NxNative games have different orientation preferences.
    id orientationSetting = NSUserDefaults.guestAppInfo[@"LCOrientationLock"];
    NSInteger orientation = [orientationSetting respondsToSelector:@selector(integerValue)]
        ? [orientationSetting integerValue] : 0;
    NSUserDefaults *prefs=[[NSUserDefaults alloc] initWithSuiteName:group];
    // Sync the guest mask with the explicit ZN lock before asking UIKit.
    // Auto leaves the guest's own preference alone outside immersive mode.
    if (orientation==1) setenv("DM_ROTATION","landscape",1);
    else if (orientation==2) setenv("DM_ROTATION","portrait",1);
    if (orientation != 1 && orientation != 2) {
        // Disabled/Auto: do not force rotation, but CLEAR the launcher's
        // portrait-only supported-orientation mask. Otherwise Auto stays
        // portrait-locked in the same process even with device rotation on.
        Class bridge = NSClassFromString(@"StrataNxGameOrientationBridge");
        SEL restoreAuto = NSSelectorFromString(@"applyAuto");
        if (bridge && [bridge respondsToSelector:restoreAuto]) {
            void (*call)(id, SEL) = (void *)[bridge methodForSelector:restoreAuto];
            call(bridge, restoreAuto);
            if (@available(iOS 16.0, *)) {
                [window.rootViewController setNeedsUpdateOfSupportedInterfaceOrientations];
                if (window.rootViewController != root)
                    [root setNeedsUpdateOfSupportedInterfaceOrientations];
            } else {
                [UIViewController attemptRotationToDeviceOrientation];
            }
        }
        return;
    }
    BOOL landscape = orientation == 1;

    // AppDelegate supportedInterfaceOrientationsForWindow reads the shared
    // LiveBoardOrientation mask. Clear the launcher's portrait lock only for
    // this actual NxNative guest before requesting UIWindowScene geometry.
    Class bridge = NSClassFromString(@"StrataNxGameOrientationBridge");
    SEL apply = NSSelectorFromString(@"apply:");
    if (bridge && [bridge respondsToSelector:apply]) {
        void (*call)(id, SEL, NSNumber *) = (void *)[bridge methodForSelector:apply];
        call(bridge, apply, @(landscape));
    }
    UIWindowScene *scene = window.windowScene;
    BOOL satisfied = landscape ? UIInterfaceOrientationIsLandscape(scene.interfaceOrientation)
                               : (scene.interfaceOrientation == UIInterfaceOrientationPortrait);
    // Invalidate UIKit's cached mask even when the scene is already in the
    // requested orientation. The scheduled launch retries are bounded; do
    // not permanently suppress a later request if UIKit did not rotate.
    NSString *requested = landscape ? @"landscape" : @"portrait";
    if (@available(iOS 16.0, *)) {
        UIInterfaceOrientationMask mask = landscape ? UIInterfaceOrientationMaskLandscape
                                                   : UIInterfaceOrientationMaskPortrait;
        [root setNeedsUpdateOfSupportedInterfaceOrientations];
        if (window.rootViewController != root) {
            [window.rootViewController setNeedsUpdateOfSupportedInterfaceOrientations];
        }
        if (satisfied) return;
        UIWindowSceneGeometryPreferencesIOS *geometry =
            [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:mask];
        [scene requestGeometryUpdateWithPreferences:geometry errorHandler:^(NSError *error) {
            NSLog(@"[Strata] NxNative guest orientation %@ rejected: %@", requested, error.localizedDescription);
        }];
    } else {
        [UIViewController attemptRotationToDeviceOrientation];
    }
}

@interface StrataControlsWindow : UIWindow
@end
@implementation StrataControlsWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return hit == self.rootViewController.view ? nil : hit;
}
@end
@interface StrataControlsController : UIViewController
@property(nonatomic) UIInterfaceOrientationMask orientationMask;
@end
@implementation StrataControlsController
- (BOOL)prefersStatusBarHidden { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return self.orientationMask ?: UIInterfaceOrientationMaskAllButUpsideDown; }
@end
@interface StrataGuestControls : NSObject<UIGestureRecognizerDelegate, UIScrollViewDelegate>
@property(nonatomic) NSString *group;
@property(nonatomic) NSString *appName;
@property(nonatomic) NSString *currentKey;
@property(nonatomic) BOOL separateProcess;
@property(nonatomic) BOOL hostMode;
@property(nonatomic) UIWindow *panel;
@property(nonatomic, weak) UIWindow *previousKeyWindow;
@property(nonatomic) NSHashTable<UIWindow *> *installedWindows;
@property(nonatomic) CGFloat cardStride;
@property(nonatomic) NSMutableArray<NSDictionary *> *deck;      // {view, body, header, entry}
@property(nonatomic) CGRect deckBounds;
@property(nonatomic) CGFloat deckPosition;
@property(nonatomic) NSInteger deckPage;
@property(nonatomic) NSInteger deckMode;                         // 0 none, 1 browse, 2 lift, 3 home
@property(nonatomic) NSInteger deckLiftIndex;
@property(nonatomic) CGFloat deckLiftOffset;
@property(nonatomic, weak) UIView *deckRoot;
- (void)request:(NSString *)action;
@end
static __weak StrataGuestControls *ZNReturnHomeControls;
static __weak UIAlertController *ZNReturnHomeAlert;
static void ZNConfirmReturnHome(UIControl *gear) {
    StrataGuestControls *controls=ZNReturnHomeControls;
    UIWindow *window=gear.window;
    if (!controls || controls.hostMode || !window || window.hidden || ZNReturnHomeAlert) return;
    UIViewController *presenter=window.rootViewController;
    while (presenter.presentedViewController && !presenter.presentedViewController.isBeingDismissed)
        presenter=presenter.presentedViewController;
    if (!presenter || !presenter.viewIfLoaded.window || [presenter isKindOfClass:UIAlertController.class]) return;
    // Match the native gear menu behavior: release virtual input before
    // presenting modal UI so a held game key cannot get stuck.
    UIView *pad=gear.superview;
    if ([NSStringFromClass(pad.class) isEqualToString:@"DmGamepad"] && [pad respondsToSelector:@selector(reset)])
        ((void (*)(id,SEL))[pad methodForSelector:@selector(reset)])(pad,@selector(reset));
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:NSLocalizedString(@"zn.guest.returnHome.title", @"Return-to-home confirmation title")
        message:NSLocalizedString(@"zn.guest.returnHome.message", @"Return-to-home confirmation message")
        preferredStyle:UIAlertControllerStyleAlert];
    ZNReturnHomeAlert=alert;
    __weak StrataGuestControls *weakControls=controls;
    UIAlertAction *no=[UIAlertAction actionWithTitle:NSLocalizedString(@"zn.common.no", @"No") style:UIAlertActionStyleCancel handler:^(__unused UIAlertAction *action){
        ZNReturnHomeAlert=nil;
    }];
    [alert addAction:no];
    [alert addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"zn.common.yes", @"Yes") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action){
        ZNReturnHomeAlert=nil;
        [weakControls request:@"returnHome"];
    }]];
    alert.preferredAction=no;
    [presenter presentViewController:alert animated:YES completion:nil];
}
#include "ZNBootIntro.h"

@implementation StrataGuestControls
- (void)installInWindow:(UIWindow *)window {
    if (!window || [self.installedWindows containsObject:window]) return;
    StrataApplyNxGameOrientation(window, self.group);
    StrataInstallNxSkin(window, self.group);
    if (!self.hostMode && ![window isKindOfClass:StrataControlsWindow.class]) {
        ZNInstallStandaloneHUD(window,self.group);
        ZNBootInstall(window,self.group,self.currentKey);
    }
    // The guest's Metal view can be created after the window becomes visible.
    // Retry while NxNative finishes constructing its root and native gamepad. The root-layout hook takes over once attached.
    __weak UIWindow *weakWindow = window;
    NSString *group = [self.group copy];
    BOOL guestHUD=!self.hostMode && ![window isKindOfClass:StrataControlsWindow.class];
    for (NSNumber *delay in @[@1, @4, @12, @24, @40, @60]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            UIWindow *liveWindow = weakWindow;
            if (liveWindow) {
                StrataApplyNxGameOrientation(liveWindow, group);
                StrataInstallNxSkin(liveWindow, group);
                if (guestHUD) ZNInstallStandaloneHUD(liveWindow,group);
            }
        });
    }
    [self.installedWindows addObject:window];
    UITapGestureRecognizer *gesture = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(toggle:)];
    gesture.numberOfTouchesRequired = 3;
    gesture.cancelsTouchesInView = window == self.panel;
    gesture.delaysTouchesEnded = window == self.panel;
    gesture.delaysTouchesBegan = NO;
    gesture.delegate = self;
    [window addGestureRecognizer:gesture];
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    // Card swipe-up pans must not run alongside the horizontal card scroll.
    if ([gesture isKindOfClass:UIPanGestureRecognizer.class] && objc_getAssociatedObject(gesture.view, @selector(cardPanned:))) return NO;
    return YES;
}
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    if (![gesture isKindOfClass:UIPanGestureRecognizer.class] || !objc_getAssociatedObject(gesture.view, @selector(cardPanned:))) return YES;
    CGPoint velocity = [(UIPanGestureRecognizer *)gesture velocityInView:gesture.view];
    return velocity.y < 0 && fabs(velocity.y) > fabs(velocity.x) * 1.2;   // mostly-vertical, upward
}
- (void)scrollViewWillEndDragging:(UIScrollView *)scrollView withVelocity:(CGPoint)velocity targetContentOffset:(inout CGPoint *)target {
    if (self.cardStride <= 0) return;
    CGFloat page = round(target->x / self.cardStride);
    if (velocity.x > 0.3) page = floor(scrollView.contentOffset.x / self.cardStride) + 1;
    else if (velocity.x < -0.3) page = ceil(scrollView.contentOffset.x / self.cardStride) - 1;
    CGFloat maxX = MAX(0, scrollView.contentSize.width - scrollView.bounds.size.width);
    target->x = MIN(maxX, MAX(0, page * self.cardStride));
}
- (void)hide {
    self.panel.hidden = YES;
    self.panel = nil;
    if (!self.previousKeyWindow.hidden) [self.previousKeyWindow makeKeyWindow];
    self.previousKeyWindow = nil;
}
- (void)request:(NSString *)action {
    if (self.hostMode) {
        [self hide];
        if ([action isEqualToString:@"minimize"]) [NSNotificationCenter.defaultCenter postNotificationName:@"StrataMinimizeAllWindows" object:nil];
        return;
    }
    BOOL returnHome=[action isEqualToString:@"returnHome"];
    if (!self.separateProcess) {
        [self hide];
        // Explicit Home uses the bootstrap's deliberate UI route, which
        // clears auto-resume even if a background notification arrives later.
        [NSUserDefaults.lcUserDefaults removeObjectForKey:@"selected"];
        if (returnHome) {
            [NSUserDefaults.lcUserDefaults setObject:@"ui" forKey:@"selected"];
            [NSUserDefaults.lcUserDefaults removeObjectForKey:@"StrataResumeGuest"];
        }
        [NSUserDefaults.lcUserDefaults removeObjectForKey:@"selectedContainer"];
        [NSUserDefaults.lcUserDefaults removeObjectForKey:@"launchAppUrlScheme"];
        [LCSharedUtils launchToGuestAppWithClassicMode:0];
        return;
    }
    // The existing extension request handler closes only the requesting PID.
    // No switcher, minimize, or close-all operation is requested.
    if (returnHome) action=@"close";
    NSURL *root = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:self.group];
    if (!root) { [self showError:@"ZN's shared container is unavailable. Reinstall with all extensions kept, then reopen this app from ZN."]; return; }
    NSURL *directory = [root URLByAppendingPathComponent:@"Library/StrataControls"];
    NSError *error = nil;
    if (![NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:&error]) { [self showError:error.localizedDescription]; return; }
    NSDictionary *request = @{@"id":NSUUID.UUID.UUIDString, @"pid":@(getpid()), @"action":action, @"timestamp":@(NSDate.date.timeIntervalSince1970)};
    NSData *data = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
    if ([data writeToURL:[directory URLByAppendingPathComponent:@"request.json"] options:NSDataWritingAtomic error:nil]) {
        [self hide];
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFSTR("com.strata.controls.request"), NULL, NULL, true);
    } else { [self showError:@"The app controls request could not be saved. Return to ZN and reopen this app."]; }
}
- (void)selectEntry:(NSDictionary *)entry close:(BOOL)close {
    if (close && [entry[@"key"] isEqualToString:self.currentKey]) { [self request:@"close"]; return; }
    if (!close && [entry[@"key"] isEqualToString:self.currentKey]) { [self hide]; return; }
    NSURL *root = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:self.group];
    NSURL *directory = [root URLByAppendingPathComponent:@"Library/StrataControls"];
    NSError *error = nil;
    if (!directory || ![NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:&error]) {
        [self showError:error.localizedDescription ?: @"ZN's shared container is unavailable."]; return;
    }
    NSDictionary *command = @{@"key":entry[@"key"], @"close":@(close), @"timestamp":@(NSDate.date.timeIntervalSince1970)};
    NSData *data = [NSJSONSerialization dataWithJSONObject:command options:0 error:nil];
    if (![data writeToURL:[directory URLByAppendingPathComponent:@"switch.json"] options:NSDataWritingAtomic error:&error]) { [self showError:error.localizedDescription]; return; }
    if (self.hostMode) {
        [self hide];
        [NSNotificationCenter.defaultCenter postNotificationName:@"StrataLaunchFromControls" object:nil];
    } else [self request:@"library"];
}
/// Closes another running app without leaving the switcher.
- (void)closeInBackground:(NSDictionary *)entry {
    NSURL *root = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:self.group];
    NSURL *directory = [root URLByAppendingPathComponent:@"Library/StrataControls"];
    if (!directory || ![NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:nil]) return;
    NSDictionary *command = @{@"key":entry[@"key"], @"close":@YES, @"timestamp":@(NSDate.date.timeIntervalSince1970)};
    [[NSJSONSerialization dataWithJSONObject:command options:0 error:nil] writeToURL:[directory URLByAppendingPathComponent:@"switch.json"] atomically:YES];
    if (self.hostMode) { [NSNotificationCenter.defaultCenter postNotificationName:@"StrataLaunchFromControls" object:nil]; return; }
    NSDictionary *request = @{@"id":NSUUID.UUID.UUIDString, @"pid":@(getpid()), @"action":@"closeOther", @"timestamp":@(NSDate.date.timeIntervalSince1970)};
    [[NSJSONSerialization dataWithJSONObject:request options:0 error:nil] writeToURL:[directory URLByAppendingPathComponent:@"request.json"] atomically:YES];
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFSTR("com.strata.controls.request"), NULL, NULL, true);
}
- (void)showError:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"App controls unavailable" message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    UIViewController *presenter=self.panel.rootViewController;
    if (!presenter) {
        for (UIWindow *window in self.installedWindows) {
            if (window.isKeyWindow && !window.hidden) { presenter=window.rootViewController; break; }
        }
    }
    while (presenter.presentedViewController && !presenter.presentedViewController.isBeingDismissed)
        presenter=presenter.presentedViewController;
    [presenter presentViewController:alert animated:YES completion:nil];
}
- (UIButton *)button:(NSString *)title action:(void (^)(void))action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *config;
    config = UIButtonConfiguration.plainButtonConfiguration;
    NSString *symbol = [title isEqualToString:@"Library"] ? @"square.grid.2x2" : ([title isEqualToString:@"Minimize"] ? @"rectangle.stack.badge.minus" : ([title isEqualToString:@"⌄"] ? @"chevron.down" : nil));
    if (symbol) config.image = [UIImage systemImageNamed:symbol];
    else config.title = title;
    config.contentInsets = NSDirectionalEdgeInsetsMake(8, 4, 8, 4);
    button.accessibilityLabel = [title isEqualToString:@"⌄"] ? @"Hide app strip" : title;
    config.baseForegroundColor = UIColor.whiteColor;
    config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    button.configuration = config;
    [button addAction:[UIAction actionWithHandler:^(UIAction *item) { action(); }] forControlEvents:UIControlEventTouchUpInside];
    return button;
}

#pragma mark - Card switcher
// Full-screen card switcher: current app first (live snapshot), then running and pinned apps (icons).
// Tap a card to switch, swipe it up to close it (or unpin a pinned app), tap the background or Home to leave.
- (NSURL *)snapshotURLForKey:(NSString *)key {
    NSURL *root = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:self.group];
    if (!root || key.length == 0) return nil;
    NSString *safe = [[key componentsSeparatedByCharactersInSet:[[NSCharacterSet alphanumericCharacterSet] invertedSet]] componentsJoinedByString:@"_"];
    NSURL *dir = [root URLByAppendingPathComponent:@"Library/StrataControls/Snapshots" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir URLByAppendingPathComponent:[safe stringByAppendingString:@".jpg"]];
}
/// Saves the current app's screen for its switcher card. Metal-only screens can come out black;
/// those are skipped so the card falls back to the app icon.
- (void)saveSnapshotOfWindow:(UIWindow *)window {
    NSURL *url = [self snapshotURLForKey:self.currentKey];
    if (!url || !window || window.bounds.size.width < 10) return;
    CGFloat scale = MIN(1.0, 640.0 / MAX(window.bounds.size.width, window.bounds.size.height)) * window.screen.scale;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat]; format.scale = scale; format.opaque = YES;
    UIImage *image = [[[UIGraphicsImageRenderer alloc] initWithSize:window.bounds.size format:format] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [window drawViewHierarchyInRect:window.bounds afterScreenUpdates:NO];
    }];
    unsigned char pixel[4] = {0};
    CGContextRef tiny = CGBitmapContextCreate(pixel, 1, 1, 8, 4, CGColorSpaceCreateDeviceRGB(), kCGImageAlphaPremultipliedLast);
    if (tiny && image.CGImage) { CGContextDrawImage(tiny, CGRectMake(0, 0, 1, 1), image.CGImage); }
    if (tiny) CGContextRelease(tiny);
    if (pixel[0] + pixel[1] + pixel[2] < 9) return;
    [UIImageJPEGRepresentation(image, 0.7) writeToURL:url atomically:YES];
}
- (UIImage *)snapshotForKey:(NSString *)key {
    NSURL *url = [self snapshotURLForKey:key];
    return url ? [UIImage imageWithContentsOfFile:url.path] : nil;
}
- (NSArray *)switcherEntries:(NSArray **)pinnedOut {
    NSURL *root = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:self.group];
    NSData *data = root ? [NSData dataWithContentsOfURL:[root URLByAppendingPathComponent:@"Library/StrataControls/library.json"]] : nil;
    NSArray *all = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![all isKindOfClass:NSArray.class]) all = @[];
    NSUserDefaults *settings = [[NSUserDefaults alloc] initWithSuiteName:self.group];
    NSArray *pinned = [settings stringArrayForKey:@"StrataSwitcherPinnedApps"] ?: @[];
    NSArray *recents = [settings stringArrayForKey:@"StrataRecentApps"] ?: @[];
    if (pinnedOut) *pinnedOut = pinned;
    NSMutableDictionary *byKey = [NSMutableDictionary new];
    for (NSDictionary *entry in all) if ([entry isKindOfClass:NSDictionary.class] && [entry[@"key"] isKindOfClass:NSString.class]) byKey[entry[@"key"]] = entry;
    NSMutableArray *ordered = [NSMutableArray new]; NSMutableSet *seen = [NSMutableSet new];
    void (^add)(NSString *) = ^(NSString *key) { NSDictionary *entry = byKey[key]; if (entry && ![seen containsObject:key]) { [seen addObject:key]; [ordered addObject:entry]; } };
    if (self.currentKey) add(self.currentKey);
    for (NSDictionary *entry in all) if ([entry isKindOfClass:NSDictionary.class] && [entry[@"running"] isEqualToString:@"1"]) add(entry[@"key"]);
    for (NSString *key in recents) if ([key isKindOfClass:NSString.class]) add(key);
    for (NSString *key in pinned) if ([key isKindOfClass:NSString.class]) add(key);
    return ordered;
}
- (void)cardPanned:(UIPanGestureRecognizer *)pan {
    UIView *card = pan.view;
    CGFloat dy = MIN(0, [pan translationInView:card.superview].y);
    if (pan.state == UIGestureRecognizerStateChanged) {
        card.transform = CGAffineTransformMakeTranslation(0, dy);
        card.alpha = 1 - MIN(0.6, -dy / 600);
    } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        BOOL dismiss = dy < -120 || [pan velocityInView:card.superview].y < -900;
        NSDictionary *entry = objc_getAssociatedObject(card, @selector(cardPanned:));
        if (!dismiss || !entry) { [UIView animateWithDuration:0.25 animations:^{ card.transform = CGAffineTransformIdentity; card.alpha = 1; }]; return; }
        [UIView animateWithDuration:0.22 animations:^{ card.transform = CGAffineTransformMakeTranslation(0, -card.superview.bounds.size.height); card.alpha = 0; } completion:^(BOOL finished) {
            BOOL isRunning = [entry[@"key"] isEqualToString:self.currentKey] || [entry[@"running"] isEqualToString:@"1"];
            if (isRunning) { [self selectEntry:entry close:YES]; return; }
            NSUserDefaults *settings = [[NSUserDefaults alloc] initWithSuiteName:self.group];
            for (NSString *list in @[@"StrataSwitcherPinnedApps", @"StrataRecentApps"]) {
                NSMutableArray *values = [[settings stringArrayForKey:list] mutableCopy] ?: [NSMutableArray new];
                [values removeObject:entry[@"key"]]; [settings setObject:values forKey:list];
            }
            [UIView animateWithDuration:0.2 animations:^{ card.hidden = YES; [card.superview layoutIfNeeded]; }];
        }];
    }
}
/// iOS-style open: the tapped card grows to fill the screen, the rest of the switcher fades away.
- (void)zoomCard:(UIView *)card inRoot:(UIView *)root completion:(void (^)(void))completion {
    UIView *portal = [card viewWithTag:7701];
    if (portal) {
        // Live card: grow the card itself (the running app keeps drawing) to full screen.
        CGRect from = [card convertRect:card.bounds toView:root];
        [root addSubview:card]; card.frame = from;
        [UIView animateWithDuration:0.36 delay:0 usingSpringWithDamping:0.9 initialSpringVelocity:0 options:0 animations:^{
            card.frame = root.bounds; card.layer.cornerRadius = 0;
            portal.transform = CGAffineTransformIdentity; portal.center = CGPointMake(CGRectGetMidX(root.bounds), CGRectGetMidY(root.bounds));
            for (UIView *view in root.subviews) if (view != card) view.alpha = 0;
        } completion:^(BOOL finished) { completion(); }];
        return;
    }
    UIView *shot = [card snapshotViewAfterScreenUpdates:NO];
    if (!shot || card.bounds.size.width < 1) { completion(); return; }
    CGRect from = [card convertRect:card.bounds toView:root];
    shot.frame = from; shot.layer.cornerRadius = 22; shot.layer.cornerCurve = kCACornerCurveContinuous; shot.clipsToBounds = YES;
    [root addSubview:shot];
    card.alpha = 0;
    CGFloat scale = root.bounds.size.width / from.size.width;
    [UIView animateWithDuration:0.34 delay:0 usingSpringWithDamping:0.92 initialSpringVelocity:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        shot.center = CGPointMake(CGRectGetMidX(root.bounds), CGRectGetMidY(root.bounds));
        shot.transform = CGAffineTransformMakeScale(scale, scale);
        shot.layer.cornerRadius = 22 / scale;
        for (UIView *view in root.subviews) if (view != shot) view.alpha = 0;
    } completion:^(BOOL finished) { completion(); }];
}
#pragma mark - Live cards (host)
// Strata registers these when it hosts apps in their own processes: a live view of the app shown full screen,
// and its key. The front card then mirrors the running app live (_UIPortalView) instead of a screenshot.
static UIView *(^strataLiveViewProvider)(NSString *key);
static NSString *(^strataFrontKeyProvider)(void);
void StrataSetSwitcherProviders(UIView *(^live)(NSString *key), NSString *(^front)(void)) {
    strataLiveViewProvider = [live copy]; strataFrontKeyProvider = [front copy];
}
static UIView *StrataPortalForView(UIView *source) {
    Class portalClass = NSClassFromString(@"_UIPortalView");
    if (!portalClass || !source) return nil;
    UIView *portal = [[portalClass alloc] initWithFrame:source.bounds];
    @try {
        [portal setValue:source forKey:@"sourceView"];
        [portal setValue:@NO forKey:@"matchesAlpha"];
        [portal setValue:@NO forKey:@"matchesTransform"];
        [portal setValue:@NO forKey:@"matchesPosition"];
    } @catch (NSException *exception) { return nil; }
    portal.userInteractionEnabled = NO;
    portal.tag = 7701;
    return portal;
}

#pragma mark - iOS-style deck
// Deck geometry and gesture model adapted from ryC0's AppSwitcherView (RYSwitcherLayout / RYSwitcherDeck),
// https://github.com/Sami-Wali/ryC0, AGPL-3.0. Ported to UIKit so it also runs inside guest processes.
static CGRect StrataDeckBaseFrame(CGRect b) {
    CGSize size = CGSizeMake(b.size.width * 0.685, b.size.height * 0.685);
    return CGRectMake(CGRectGetMidX(b) - size.width / 2, CGRectGetMinY(b) + b.size.height * 0.49 - size.height / 2, size.width, size.height);
}
static CGFloat StrataDeckStride(CGRect b) { return MAX(1, b.size.width * 0.53); }
static CGRect StrataDeckFrame(NSInteger index, CGFloat position, CGRect b) {
    CGFloat distance = index - position;
    CGFloat spread = MIN(MAX(position, 0), 1);
    CGFloat offset = b.size.width * (b.size.width > b.size.height ? 0.03 : 0.075) * spread;
    CGRect frame = CGRectOffset(StrataDeckBaseFrame(b), offset, 0);
    if (distance <= 0) return CGRectOffset(frame, -distance * StrataDeckStride(b), 0);
    CGFloat depth = MIN(distance, 4);
    CGFloat peek = 0.135 + spread * 0.045;
    CGFloat inset = (MIN(distance, 1) * peek + MAX(0, distance - 1) * 0.048) * b.size.width;
    return CGRectOffset(CGRectInset(frame, frame.size.width * depth * 0.004, frame.size.height * depth * 0.008), -inset, 0);
}
static const CGFloat StrataDeckHeader = 36;   // icon row + gap above each card

- (void)layoutDeck {
    CGRect b = self.deckBounds;
    for (NSInteger i = 0; i < (NSInteger)self.deck.count; i++) {
        NSDictionary *item = self.deck[i];
        UIView *view = item[@"view"], *body = item[@"body"], *header = item[@"header"], *shade = item[@"shade"];
        CGRect frame = StrataDeckFrame(i, self.deckPosition, b);
        CGFloat lift = (self.deckMode == 2 && self.deckLiftIndex == i) ? MIN(0, self.deckLiftOffset) : 0;
        view.frame = CGRectMake(frame.origin.x, frame.origin.y - StrataDeckHeader + lift, frame.size.width, frame.size.height + StrataDeckHeader);
        body.frame = CGRectMake(0, StrataDeckHeader, frame.size.width, frame.size.height);
        body.layer.cornerRadius = MIN(frame.size.width, frame.size.height) * 0.16;
        header.frame = CGRectMake(frame.size.width * 0.08, 0, frame.size.width * 0.84, 28);
        CGFloat depth = i - self.deckPosition;
        header.alpha = MAX(0, 1 - fabs(depth));
        shade.alpha = MIN(0.28, MAX(0, depth) * 0.24);
        view.layer.zPosition = -i;
    }
}
- (void)settleDeckOn:(NSInteger)page {
    self.deckPage = MIN(MAX(page, 0), MAX(0, (NSInteger)self.deck.count - 1));
    self.deckPosition = self.deckPage; self.deckMode = 0; self.deckLiftOffset = 0;
    [UIView animateWithDuration:0.34 delay:0 usingSpringWithDamping:0.9 initialSpringVelocity:0 options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState animations:^{ [self layoutDeck]; } completion:nil];
}
- (NSInteger)deckIndexAtPoint:(CGPoint)point {
    for (NSInteger i = MAX(0, self.deckPage - 2); i < MIN((NSInteger)self.deck.count, self.deckPage + 5); i++) {
        CGRect frame = StrataDeckFrame(i, self.deckPage, self.deckBounds);
        frame.origin.y -= StrataDeckHeader; frame.size.height += StrataDeckHeader;
        if (CGRectContainsPoint(frame, point)) return i;
    }
    return NSNotFound;
}
- (void)deckPanned:(UIPanGestureRecognizer *)pan {
    CGPoint t = [pan translationInView:pan.view], v = [pan velocityInView:pan.view];
    CGRect b = self.deckBounds;
    if (pan.state == UIGestureRecognizerStateBegan) {
        CGPoint start = CGPointMake([pan locationInView:pan.view].x - t.x, [pan locationInView:pan.view].y - t.y);
        if (fabs(t.x) >= fabs(t.y)) self.deckMode = 1;
        else if (start.y > b.size.height - 45) self.deckMode = 3;
        else { NSInteger index = [self deckIndexAtPoint:start]; self.deckMode = index == NSNotFound ? 0 : 2; self.deckLiftIndex = index; }
    }
    if (pan.state == UIGestureRecognizerStateChanged) {
        if (self.deckMode == 1) {
            CGFloat proposed = self.deckPage + t.x / StrataDeckStride(b);
            CGFloat clamped = MIN(MAX(proposed, 0), MAX(0, (CGFloat)self.deck.count - 1));
            self.deckPosition = clamped + (proposed - clamped) * 0.2;   // rubber band past the ends
            [self layoutDeck];
        } else if (self.deckMode == 2) { self.deckLiftOffset = t.y; [self layoutDeck]; }
    } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        if (self.deckMode == 1) {
            CGFloat stride = StrataDeckStride(b);
            CGFloat distance = t.x / stride, predicted = (t.x + v.x * 0.25) / stride;
            CGFloat projected = MIN(MAX(predicted, distance - 1), distance + 1);
            [self settleDeckOn:self.deckPage + (NSInteger)lround(projected)];
        } else if (self.deckMode == 2) {
            BOOL fling = t.y < -28 && (t.y < -b.size.height * 0.10 || v.y < -900);
            if (fling && self.deckLiftIndex != NSNotFound) [self flyAwayDeckCard:self.deckLiftIndex velocity:-v.y];
            else [self settleDeckOn:self.deckPage];
        } else if (self.deckMode == 3) {
            self.deckMode = 0;
            if (t.y < -30) [self hide];
        } else self.deckMode = 0;
    }
}
- (void)deckTapped:(UITapGestureRecognizer *)tap {
    NSInteger index = [self deckIndexAtPoint:[tap locationInView:tap.view]];
    if (index == NSNotFound) { [self hide]; return; }
    NSDictionary *item = self.deck[index];
    __weak typeof(self) weakSelf = self;
    [self zoomCard:item[@"body"] inRoot:self.deckRoot completion:^{ [weakSelf selectEntry:item[@"entry"] close:NO]; }];
}
- (void)flyAwayDeckCard:(NSInteger)index velocity:(CGFloat)velocity {
    NSDictionary *item = self.deck[index];
    UIView *view = item[@"view"];
    CGFloat remaining = MAX(0, self.deckBounds.size.height + view.frame.origin.y);
    NSTimeInterval duration = MAX(0.14, MIN(0.24, remaining / MAX(velocity, 1)));
    self.deckMode = 0;
    [UIView animateWithDuration:duration delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
        view.frame = CGRectOffset(view.frame, 0, -self.deckBounds.size.height);
    } completion:^(BOOL finished) {
        NSDictionary *entry = item[@"entry"];
        BOOL running = [entry[@"key"] isEqualToString:self.currentKey] || [entry[@"running"] isEqualToString:@"1"];
        [view removeFromSuperview];
        [self.deck removeObjectAtIndex:index];
        if (running && [entry[@"key"] isEqualToString:self.currentKey] && !self.hostMode) {
            // Closing the app the switcher lives in: in its own process, ask Strata to close it and
            // reopen the switcher there, so the switcher stays up like iOS.
            if (self.separateProcess) [self request:@"closeReopen"]; else [self selectEntry:entry close:YES];
            return;
        }
        if (running) [self closeInBackground:entry];   // like iOS: the switcher stays open
        NSUserDefaults *settings = [[NSUserDefaults alloc] initWithSuiteName:self.group];
        for (NSString *list in @[@"StrataSwitcherPinnedApps", @"StrataRecentApps"]) {
            NSMutableArray *values = [[settings stringArrayForKey:list] mutableCopy] ?: [NSMutableArray new];
            [values removeObject:entry[@"key"]]; [settings setObject:values forKey:list];
        }
        [self settleDeckOn:MIN(self.deckPage, (NSInteger)self.deck.count - 1)];
    }];
}

- (void)presentCardsInController:(StrataControlsController *)controller window:(UIWindow *)window source:(UIWindow *)source {
    if (!self.hostMode) [self saveSnapshotOfWindow:source];
    NSArray *entries = [self switcherEntries:nil];
    UIView *root = controller.view;
    self.deckRoot = root;
    UIVisualEffectView *backdrop = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterialDark]];
    backdrop.frame = root.bounds; backdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    backdrop.accessibilityIdentifier = @"strata.switcher.cards";
    [root addSubview:backdrop];
    UIView *dim = [[UIView alloc] initWithFrame:root.bounds]; dim.backgroundColor = [UIColor colorWithWhite:0 alpha:0.14];
    dim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight; dim.userInteractionEnabled = NO;
    [backdrop.contentView addSubview:dim];
    UIView *stage = [[UIView alloc] initWithFrame:root.bounds];
    stage.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [backdrop.contentView addSubview:stage];
    self.deckBounds = root.bounds;
    self.deck = [NSMutableArray new];
    self.deckPage = 0; self.deckPosition = 0; self.deckMode = 0;
    UIView *intro = [source snapshotViewAfterScreenUpdates:NO];
    UIView *liveSnapshot = [source snapshotViewAfterScreenUpdates:NO];
    for (NSDictionary *entry in entries) {
        BOOL isCurrent = [entry[@"key"] isEqualToString:self.currentKey];
        UIImage *icon = [UIImage imageWithData:[[NSData alloc] initWithBase64EncodedString:entry[@"icon"] ?: @"" options:0]] ?: [UIImage systemImageNamed:@"app.fill"];
        UIView *view = [UIView new];
        CGRect base = StrataDeckBaseFrame(root.bounds);
        UIView *body = [[UIView alloc] initWithFrame:CGRectMake(0, 0, base.size.width, base.size.height)];
        body.backgroundColor = UIColor.secondarySystemBackgroundColor;
        body.layer.cornerCurve = kCACornerCurveContinuous; body.clipsToBounds = YES;
        body.accessibilityLabel = entry[@"name"] ?: @"App";
        body.accessibilityIdentifier = [@"strata.switcher.card." stringByAppendingString:entry[@"key"]];
        UIImage *shotImage = isCurrent ? nil : [self snapshotForKey:entry[@"key"]];
        UIView *liveSource = (self.hostMode && isCurrent && strataLiveViewProvider) ? strataLiveViewProvider(entry[@"key"]) : nil;
        UIView *portal = liveSource ? StrataPortalForView(liveSource) : nil;
        if (portal) {
            portal.bounds = liveSource.bounds;
            portal.transform = CGAffineTransformMakeScale(base.size.width / MAX(1, liveSource.bounds.size.width), base.size.height / MAX(1, liveSource.bounds.size.height));
            portal.center = CGPointMake(base.size.width / 2, base.size.height / 2);
            [body addSubview:portal];
        } else if (isCurrent && liveSnapshot) {
            liveSnapshot.userInteractionEnabled = NO;
            liveSnapshot.bounds = source.bounds;
            liveSnapshot.transform = CGAffineTransformMakeScale(base.size.width / MAX(1, source.bounds.size.width), base.size.height / MAX(1, source.bounds.size.height));
            liveSnapshot.center = CGPointMake(base.size.width / 2, base.size.height / 2);
            [body addSubview:liveSnapshot];
        } else if (shotImage) {
            UIImageView *shot = [[UIImageView alloc] initWithImage:shotImage];
            shot.frame = body.bounds; shot.clipsToBounds = YES;
            shot.contentMode = UIViewContentModeScaleAspectFill; shot.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [body addSubview:shot];
        } else {
            UIImageView *big = [[UIImageView alloc] initWithImage:icon];
            big.layer.cornerRadius = 14; big.clipsToBounds = YES;
            big.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
            big.frame = CGRectMake(0, 0, 64, 64);
            big.center = CGPointMake(base.size.width / 2, base.size.height / 2);
            [body addSubview:big];
        }
        UIView *shade = [[UIView alloc] initWithFrame:body.bounds]; shade.backgroundColor = UIColor.blackColor; shade.alpha = 0; shade.userInteractionEnabled = NO;
        shade.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [body addSubview:shade];
        UIStackView *header = [UIStackView new]; header.axis = UILayoutConstraintAxisHorizontal; header.spacing = 8; header.alignment = UIStackViewAlignmentCenter;
        UIImageView *small = [[UIImageView alloc] initWithImage:icon]; small.layer.cornerRadius = 6.5; small.clipsToBounds = YES;
        [small.widthAnchor constraintEqualToConstant:28].active = YES; [small.heightAnchor constraintEqualToConstant:28].active = YES;
        UILabel *name = [UILabel new]; name.text = entry[@"name"] ?: @"App"; name.textColor = UIColor.whiteColor;
        name.font = [UIFont systemFontOfSize:18 weight:UIFontWeightSemibold]; name.lineBreakMode = NSLineBreakByTruncatingTail;
        [header addArrangedSubview:small]; [header addArrangedSubview:name];
        [view addSubview:header]; [view addSubview:body];
        [stage addSubview:view];
        [self.deck addObject:@{@"view": view, @"body": body, @"header": header, @"shade": shade, @"entry": entry}];
    }
    if (entries.count == 0) {
        UILabel *empty = [UILabel new]; empty.text = @"No open apps"; empty.textColor = [UIColor colorWithWhite:1 alpha:0.8];
        empty.font = [UIFont systemFontOfSize:17 weight:UIFontWeightMedium]; [empty sizeToFit];
        empty.center = CGPointMake(CGRectGetMidX(root.bounds), CGRectGetMidY(root.bounds));
        [stage addSubview:empty];
    }
    [self layoutDeck];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(deckPanned:)];
    pan.maximumNumberOfTouches = 1;
    [stage addGestureRecognizer:pan];
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(deckTapped:)];
    [tap requireGestureRecognizerToFail:pan];
    [stage addGestureRecognizer:tap];
    // iOS-style open: the current screen shrinks into the front card.
    NSDictionary *front = self.deck.firstObject;
    if (intro && front && [front[@"entry"][@"key"] isEqualToString:self.currentKey] && !UIAccessibilityIsReduceMotionEnabled()) {
        CGRect target = StrataDeckFrame(0, 0, root.bounds);
        UIView *frontView = front[@"view"];
        intro.frame = root.bounds; intro.clipsToBounds = YES; intro.layer.cornerCurve = kCACornerCurveContinuous;
        [root addSubview:intro];
        backdrop.alpha = 0; frontView.alpha = 0;
        CGFloat scale = target.size.width / MAX(1, root.bounds.size.width);
        [UIView animateWithDuration:0.36 delay:0 usingSpringWithDamping:0.9 initialSpringVelocity:0 options:0 animations:^{
            intro.center = CGPointMake(CGRectGetMidX(target), CGRectGetMidY(target));
            intro.transform = CGAffineTransformMakeScale(scale, scale);
            intro.layer.cornerRadius = MIN(target.size.width, target.size.height) * 0.16 / MAX(0.01, scale);
            backdrop.alpha = 1;
        } completion:^(BOOL finished) { frontView.alpha = 1; [intro removeFromSuperview]; }];
    }
}
- (void)toggle:(UITapGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateRecognized) return;
    [self toggleFromWindow:gesture.view.window ?: (UIWindow *)gesture.view];
}
- (void)toggleFromWindow:(UIWindow *)source {
    if (self.panel) { [self hide]; return; }
    UIWindowScene *scene = source.windowScene;
    UIWindow *window = scene ? [[StrataControlsWindow alloc] initWithWindowScene:scene] : [[StrataControlsWindow alloc] initWithFrame:source.bounds];
    if (scene) window.frame = scene.coordinateSpace.bounds;
    window.multipleTouchEnabled = YES;
    window.accessibilityIdentifier = @"strata.controls.window";
    window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    window.windowLevel = UIWindowLevelAlert + 1;
    window.backgroundColor = UIColor.clearColor;
    StrataControlsController *controller = [StrataControlsController new];
    UIInterfaceOrientation orientation = scene ? scene.interfaceOrientation : UIApplication.sharedApplication.statusBarOrientation;
    if (orientation != UIInterfaceOrientationUnknown) controller.orientationMask = 1 << orientation;
    window.rootViewController = controller;
    controller.view.multipleTouchEnabled = YES;
    controller.view.backgroundColor = UIColor.clearColor;
    NSString *style = [[[NSUserDefaults alloc] initWithSuiteName:self.group] stringForKey:@"StrataSwitcherStyle"] ?: @"cards";
    if ([style isEqualToString:@"cards"] && self.separateProcess && !self.hostMode) {
        // This app runs in its own process inside Strata: save its snapshot, then let Strata show the deck,
        // where every running app is available and the front card is live.
        [self saveSnapshotOfWindow:source];
        [self request:@"switcher"];
        return;
    }
    if ([style isEqualToString:@"cards"]) {
        [self presentCardsInController:controller window:window source:source];
        self.previousKeyWindow = source;
        self.panel = window;
        [self installInWindow:window];
        [window makeKeyAndVisible];
        return;
    }
    UIVisualEffect *effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterialDark];
    if (@available(iOS 26.0, *)) effect = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
    UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:effect];
    glass.multipleTouchEnabled = YES;
    glass.contentView.multipleTouchEnabled = YES;
    glass.accessibilityIdentifier = @"strata.controls.panel";
    glass.layer.cornerRadius = 15;
    glass.clipsToBounds = YES;
    glass.translatesAutoresizingMaskIntoConstraints = NO;
    [controller.view addSubview:glass];
    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [glass.contentView addSubview:stack];
    __weak typeof(self) weakSelf = self;
    [stack addArrangedSubview:[self button:@"⌄" action:^{ [weakSelf hide]; }]];
    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.showsVerticalScrollIndicator = NO;
    [stack addArrangedSubview:scroll];
    UIStackView *icons = [UIStackView new];
    icons.axis = UILayoutConstraintAxisVertical; icons.spacing = 12;
    icons.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:icons];
    NSURL *root = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:self.group];
    NSData *data = [NSData dataWithContentsOfURL:[root URLByAppendingPathComponent:@"Library/StrataControls/library.json"]];
    NSArray *entries = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![entries isKindOfClass:NSArray.class]) entries = @[];
    NSUserDefaults *settings = [[NSUserDefaults alloc] initWithSuiteName:self.group];
    NSArray *pinned = [settings stringArrayForKey:@"StrataSwitcherPinnedApps"] ?: @[];
    entries = [entries filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *entry, NSDictionary *bindings) {
        if (![entry isKindOfClass:NSDictionary.class]) return NO;
        return [entry[@"running"] isEqualToString:@"1"] || [entry[@"key"] isEqualToString:self.currentKey] || [pinned containsObject:entry[@"key"]];
    }]];
    for (NSDictionary *entry in entries) {
        if (![entry isKindOfClass:NSDictionary.class] || ![entry[@"key"] isKindOfClass:NSString.class]) continue;
        UIButton *icon = [UIButton buttonWithType:UIButtonTypeCustom];
        UIImage *image = [UIImage imageWithData:[[NSData alloc] initWithBase64EncodedString:entry[@"icon"] ?: @"" options:0]];
        UIImageView *art = [[UIImageView alloc] initWithImage:image ?: [UIImage systemImageNamed:@"app"]];
        art.contentMode = UIViewContentModeScaleAspectFill;
        art.translatesAutoresizingMaskIntoConstraints = NO; art.userInteractionEnabled = NO;
        [icon addSubview:art];
        [NSLayoutConstraint activateConstraints:@[[art.leadingAnchor constraintEqualToAnchor:icon.leadingAnchor], [art.trailingAnchor constraintEqualToAnchor:icon.trailingAnchor], [art.topAnchor constraintEqualToAnchor:icon.topAnchor], [art.bottomAnchor constraintEqualToAnchor:icon.bottomAnchor]]];
        icon.layer.cornerRadius = 17; icon.clipsToBounds = YES;
        icon.accessibilityLabel = entry[@"name"] ?: @"App";
        [icon.heightAnchor constraintEqualToConstant:72].active = YES;
        [icon addAction:[UIAction actionWithHandler:^(UIAction *action) { [weakSelf selectEntry:entry close:NO]; }] forControlEvents:UIControlEventTouchUpInside];
        UIAction *open = [UIAction actionWithTitle:NSLocalizedString(@"zn.app.open", @"Open app") image:[UIImage systemImageNamed:@"play"] identifier:nil handler:^(UIAction *action) { [weakSelf selectEntry:entry close:NO]; }];
        UIAction *close = [UIAction actionWithTitle:NSLocalizedString(@"zn.app.close", @"Close app") image:[UIImage systemImageNamed:@"xmark.circle"] identifier:nil handler:^(UIAction *action) { [weakSelf selectEntry:entry close:YES]; }];
        close.attributes = UIMenuElementAttributesDestructive;
        BOOL running = [entry[@"key"] isEqualToString:self.currentKey] || [entry[@"running"] isEqualToString:@"1"];
        BOOL isPinned = [pinned containsObject:entry[@"key"]];
        UIAction *pin = [UIAction actionWithTitle:isPinned ? NSLocalizedString(@"zn.app.unpin", @"Unpin") : NSLocalizedString(@"zn.app.pin", @"Pin app") image:[UIImage systemImageNamed:@"pin"] identifier:nil handler:^(UIAction *action) {
            NSMutableArray *values = [[settings stringArrayForKey:@"StrataSwitcherPinnedApps"] mutableCopy] ?: [NSMutableArray new];
            if ([values containsObject:entry[@"key"]]) [values removeObject:entry[@"key"]]; else [values addObject:entry[@"key"]];
            [settings setObject:values forKey:@"StrataSwitcherPinnedApps"];
        }];
        icon.menu = [UIMenu menuWithTitle:entry[@"name"] ?: @"App" children:running ? @[open, close, pin] : @[open, pin]];
        [icons addArrangedSubview:icon];
    }
    if (entries.count == 0) {
        UILabel *empty = [UILabel new]; empty.text = @"No open apps"; empty.numberOfLines = 2; empty.textAlignment = NSTextAlignmentCenter; empty.font = [UIFont systemFontOfSize:12]; empty.textColor = UIColor.secondaryLabelColor;
        [icons addArrangedSubview:empty];
    }
    [stack addArrangedSubview:[self button:@"Minimize" action:^{ [weakSelf request:@"minimize"]; }]];
    [NSLayoutConstraint activateConstraints:@[
        [glass.trailingAnchor constraintEqualToAnchor:controller.view.safeAreaLayoutGuide.trailingAnchor constant:-8],
        [glass.centerYAnchor constraintEqualToAnchor:controller.view.centerYAnchor],
        [glass.widthAnchor constraintEqualToConstant:96],
        [glass.heightAnchor constraintEqualToConstant:MIN(window.bounds.size.height * 0.72, MAX(230, entries.count * 84 + 152))],
        [stack.leadingAnchor constraintEqualToAnchor:glass.contentView.leadingAnchor constant:12],
        [stack.trailingAnchor constraintEqualToAnchor:glass.contentView.trailingAnchor constant:-12],
        [stack.topAnchor constraintEqualToAnchor:glass.contentView.topAnchor constant:10],
        [stack.bottomAnchor constraintEqualToAnchor:glass.contentView.bottomAnchor constant:-10],
        [icons.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor],
        [icons.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor],
        [icons.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
        [icons.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor],
        [icons.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor],
    ]];
    self.previousKeyWindow = source;
    self.panel = window;
    [self installInWindow:window];
    [window makeKeyAndVisible];
}
@end
void StrataStartGuestControls(NSString *group, NSString *appName, BOOL separateProcess) {
    StrataStartGuestControlsWithIdentity(group, appName, separateProcess, nil);
}
void StrataStartGuestControlsWithIdentity(NSString *group, NSString *appName, BOOL separateProcess, NSString *key) {
    static StrataGuestControls *controls;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (controls) return;
        controls = [StrataGuestControls new];
        controls.group = group;
        controls.appName = appName.lastPathComponent ?: @"Strata";
        controls.currentKey = key;
        controls.separateProcess = separateProcess;
        ZNReturnHomeControls=controls;
        controls.installedWindows = [NSHashTable weakObjectsHashTable];
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            if (controls.panel) return;
            for (UIWindowScene *scene in UIApplication.sharedApplication.connectedScenes) {
                if (![scene isKindOfClass:UIWindowScene.class]) continue;
                for (UIWindow *window in scene.windows) if (window.isKeyWindow) { [controls saveSnapshotOfWindow:window]; return; }
            }
        }];
        [NSNotificationCenter.defaultCenter addObserverForName:UIWindowDidBecomeVisibleNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            if ([note.object isKindOfClass:UIWindow.class]) [controls installInWindow:note.object];
        }];
        for (UIWindow *window in UIApplication.sharedApplication.windows) [controls installInWindow:window];
        for (UIWindowScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class]) continue;
            for (UIWindow *window in scene.windows) [controls installInWindow:window];
        }
    });
}

void StrataToggleHostControls(UIWindow *window) {
    static StrataGuestControls *host;
    if (!window) return;
    if (!host) {
        host = [StrataGuestControls new]; host.group = [LCSharedUtils appGroupID]; host.appName = @"Strata";
        host.hostMode = YES; host.installedWindows = [NSHashTable weakObjectsHashTable];
    }
    host.currentKey = strataFrontKeyProvider ? strataFrontKeyProvider() : nil;
    [host toggleFromWindow:window];
}
