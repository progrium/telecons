// The region picker behind `telecons share --select` (mh_select_region): a dimmed overlay
// on every display, like the screenshot and recording toolbar's "selected portion".
//
//   drag anywhere        draw a new rectangle (on the display the drag starts on)
//   drag inside it       move it; drag a handle (corners, edges) to resize it
//   arrow keys           move it a point (Shift: 10); with Option, grow or shrink it
//   Return, double click inside, or the Share button: share it
//   Esc or the Cancel button: share nothing
//
// The overlay windows sit above everything (the screen saver level) and are closed
// before this returns, so they are never in a captured frame. The loop pumps AppKit's
// events itself: the caller's main thread has no run loop of its own.
#import <AppKit/AppKit.h>
#include <math.h>
#include "mh_internal.h"

static const CGFloat kHandle = 8;   // handle size (points)
static const CGFloat kGrab = 10;    // how far from an edge still grabs it
static const CGFloat kMinSize = 16; // smallest rectangle (points)

typedef enum { DRAG_NONE, DRAG_NEW, DRAG_MOVE, DRAG_RESIZE } drag_kind;
// Edges a resize moves.
enum { EDGE_L = 1, EDGE_R = 2, EDGE_B = 4, EDGE_T = 8 };

@class MHSelectView;

// The picker's state, shared by the views on every screen.
@interface MHSelectState : NSObject
@property(nonatomic) NSInteger screen; // index in `screens` of the selection's screen; -1 none
@property(nonatomic) NSRect sel;       // in that screen's view coordinates (bottom-left origin)
@property(nonatomic) BOOL done, confirmed;
@property(nonatomic, strong) NSArray<NSScreen *> *screens;
@property(nonatomic, strong) NSMutableArray<MHSelectView *> *views;
- (void)redraw;
@end

@implementation MHSelectState
- (void)redraw {
    for (NSView *v in self.views) v.needsDisplay = YES;
}
@end

@interface MHSelectWindow : NSWindow
@end
@implementation MHSelectWindow
- (BOOL)canBecomeKeyWindow {
    return YES;
}
- (BOOL)canBecomeMainWindow {
    return YES;
}
@end

@interface MHSelectView : NSView
@property(nonatomic, weak) MHSelectState *st;
@property(nonatomic) NSInteger index; // this view's screen in st.screens
@property(nonatomic) double scale;    // the display's pixels per point (what capture sizes by)
@end

@implementation MHSelectView {
    drag_kind drag;
    int edges;
    NSPoint start;   // where the drag began
    NSRect startSel; // the selection then
    NSTrackingArea *tracking;
}

- (BOOL)acceptsFirstResponder {
    return YES;
}
- (BOOL)acceptsFirstMouse:(NSEvent *)e {
    return YES;
}
- (BOOL)isFlipped {
    return NO;
}

- (BOOL)mine {
    return self.st.screen == self.index && !NSIsEmptyRect(self.st.sel);
}

- (void)updateTrackingAreas {
    if (tracking) [self removeTrackingArea:tracking];
    tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                            options:NSTrackingMouseMoved | NSTrackingActiveAlways | NSTrackingInVisibleRect | NSTrackingMouseEnteredAndExited
                                              owner:self
                                           userInfo:nil];
    [self addTrackingArea:tracking];
    [super updateTrackingAreas];
}

// --- the toolbar under the selection: [Cancel] [Share] ----------------------------------

- (NSRect)toolbarRect {
    NSRect s = self.st.sel, b = self.bounds;
    const CGFloat w = 196, h = 40, gap = 10;
    NSRect r = NSMakeRect(NSMidX(s) - w / 2, NSMinY(s) - gap - h, w, h);
    if (NSMinY(r) < NSMinY(b) + 8) r.origin.y = NSMaxY(s) + gap;           // no room below: above
    if (NSMaxY(r) > NSMaxY(b) - 8) r.origin.y = NSMinY(s) + gap;           // nor above: inside, at the bottom
    r.origin.x = fmax(NSMinX(b) + 8, fmin(NSMinX(r), NSMaxX(b) - 8 - w)); // on screen
    return r;
}
- (NSRect)cancelRect {
    NSRect t = [self toolbarRect];
    return NSMakeRect(NSMinX(t) + 6, NSMinY(t) + 6, 80, NSHeight(t) - 12);
}
- (NSRect)shareRect {
    NSRect t = [self toolbarRect];
    return NSMakeRect(NSMinX(t) + 92, NSMinY(t) + 6, NSWidth(t) - 98, NSHeight(t) - 12);
}

// --- hit testing --------------------------------------------------------------------------

// The edges a press at `p` grabs (0: none).
- (int)edgesAt:(NSPoint)p {
    if (![self mine]) return 0;
    NSRect s = self.st.sel;
    if (!NSPointInRect(p, NSInsetRect(s, -kGrab, -kGrab))) return 0;
    int e = 0;
    if (fabs(p.x - NSMinX(s)) <= kGrab) e |= EDGE_L;
    else if (fabs(p.x - NSMaxX(s)) <= kGrab) e |= EDGE_R;
    if (fabs(p.y - NSMinY(s)) <= kGrab) e |= EDGE_B;
    else if (fabs(p.y - NSMaxY(s)) <= kGrab) e |= EDGE_T;
    return e;
}

- (void)setCursorAt:(NSPoint)p {
    int e = [self edgesAt:p];
    if ([self mine] && (NSPointInRect(p, [self cancelRect]) || NSPointInRect(p, [self shareRect]))) [[NSCursor arrowCursor] set];
    else if (e == EDGE_L || e == EDGE_R) [[NSCursor resizeLeftRightCursor] set];
    else if (e == EDGE_T || e == EDGE_B) [[NSCursor resizeUpDownCursor] set];
    else if (e) [[NSCursor crosshairCursor] set];
    else if ([self mine] && NSPointInRect(p, self.st.sel)) [[NSCursor openHandCursor] set];
    else [[NSCursor crosshairCursor] set];
}

- (void)mouseMoved:(NSEvent *)e {
    [self setCursorAt:[self convertPoint:e.locationInWindow fromView:nil]];
}
- (void)mouseEntered:(NSEvent *)e {
    [self.window makeKeyWindow];
    [self setCursorAt:[self convertPoint:e.locationInWindow fromView:nil]];
}

// --- dragging -----------------------------------------------------------------------------

- (NSRect)clamp:(NSRect)r {
    NSRect b = self.bounds;
    r.size.width = fmin(r.size.width, NSWidth(b));
    r.size.height = fmin(r.size.height, NSHeight(b));
    r.origin.x = fmax(NSMinX(b), fmin(r.origin.x, NSMaxX(b) - r.size.width));
    r.origin.y = fmax(NSMinY(b), fmin(r.origin.y, NSMaxY(b) - r.size.height));
    return r;
}

- (NSPoint)inBounds:(NSPoint)p {
    NSRect b = self.bounds;
    return NSMakePoint(fmax(NSMinX(b), fmin(p.x, NSMaxX(b))), fmax(NSMinY(b), fmin(p.y, NSMaxY(b))));
}

- (void)mouseDown:(NSEvent *)ev {
    NSPoint p = [self convertPoint:ev.locationInWindow fromView:nil];
    MHSelectState *st = self.st;
    if ([self mine]) {
        if (NSPointInRect(p, [self shareRect])) {
            st.confirmed = YES;
            st.done = YES;
            return;
        }
        if (NSPointInRect(p, [self cancelRect])) {
            st.done = YES;
            return;
        }
        if (ev.clickCount >= 2 && NSPointInRect(p, st.sel)) {
            st.confirmed = YES;
            st.done = YES;
            return;
        }
    }
    start = p;
    startSel = st.sel;
    edges = [self edgesAt:p];
    if (edges) drag = DRAG_RESIZE;
    else if ([self mine] && NSPointInRect(p, st.sel)) {
        drag = DRAG_MOVE;
        [[NSCursor closedHandCursor] set];
    } else {
        drag = DRAG_NEW;
        if (st.screen != self.index) {
            NSInteger was = st.screen;
            st.screen = self.index;
            if (was >= 0 && was < (NSInteger)st.views.count) st.views[was].needsDisplay = YES;
        }
        st.sel = NSZeroRect;
        startSel = NSZeroRect;
    }
    self.needsDisplay = YES;
}

- (void)mouseDragged:(NSEvent *)ev {
    NSPoint p = [self inBounds:[self convertPoint:ev.locationInWindow fromView:nil]];
    MHSelectState *st = self.st;
    NSRect r = startSel;
    switch (drag) {
    case DRAG_NEW:
        r = NSMakeRect(fmin(start.x, p.x), fmin(start.y, p.y), fabs(p.x - start.x), fabs(p.y - start.y));
        break;
    case DRAG_MOVE:
        r.origin.x += p.x - start.x;
        r.origin.y += p.y - start.y;
        r = [self clamp:r];
        break;
    case DRAG_RESIZE: {
        CGFloat x0 = NSMinX(r), x1 = NSMaxX(r), y0 = NSMinY(r), y1 = NSMaxY(r);
        if (edges & EDGE_L) x0 = fmin(p.x, x1 - kMinSize);
        if (edges & EDGE_R) x1 = fmax(p.x, x0 + kMinSize);
        if (edges & EDGE_B) y0 = fmin(p.y, y1 - kMinSize);
        if (edges & EDGE_T) y1 = fmax(p.y, y0 + kMinSize);
        r = NSIntersectionRect(NSMakeRect(x0, y0, x1 - x0, y1 - y0), self.bounds);
        break;
    }
    default: return;
    }
    st.sel = NSIntegralRect(r);
    self.needsDisplay = YES;
}

- (void)mouseUp:(NSEvent *)ev {
    MHSelectState *st = self.st;
    if (drag == DRAG_NEW && (NSWidth(st.sel) < kMinSize || NSHeight(st.sel) < kMinSize)) {
        // A click, or a scribble too small to share: back to what was there.
        st.sel = startSel;
        if (NSIsEmptyRect(startSel)) st.screen = -1;
    }
    drag = DRAG_NONE;
    [st redraw];
    [self setCursorAt:[self convertPoint:ev.locationInWindow fromView:nil]];
}

// --- keys -----------------------------------------------------------------------------

- (void)keyDown:(NSEvent *)ev {
    MHSelectState *st = self.st;
    NSString *ch = ev.charactersIgnoringModifiers;
    unichar k = ch.length ? [ch characterAtIndex:0] : 0;
    if (ev.keyCode == 53) { // Esc
        st.done = YES;
        return;
    }
    if (k == '\r' || k == 3) { // Return, keypad Enter
        if (st.screen >= 0 && !NSIsEmptyRect(st.sel)) {
            st.confirmed = YES;
            st.done = YES;
        }
        return;
    }
    if (st.screen < 0 || NSIsEmptyRect(st.sel)) return;
    CGFloat d = (ev.modifierFlags & NSEventModifierFlagShift) ? 10 : 1, dx = 0, dy = 0;
    switch (k) {
    case NSLeftArrowFunctionKey: dx = -d; break;
    case NSRightArrowFunctionKey: dx = d; break;
    case NSUpArrowFunctionKey: dy = d; break;
    case NSDownArrowFunctionKey: dy = -d; break;
    default: return;
    }
    MHSelectView *v = st.views[st.screen];
    NSRect r = st.sel;
    if (ev.modifierFlags & NSEventModifierFlagOption) {
        // Option: move the bottom-right corner (right and down grow it), keeping the
        // top-left corner where it is.
        const CGFloat top = NSMaxY(r);
        r.size.width = fmax(kMinSize, r.size.width + dx);
        r.size.height = fmax(kMinSize, r.size.height - dy);
        r.origin.y = top - r.size.height;
        r = NSIntersectionRect(r, v.bounds);
    } else {
        r.origin.x += dx;
        r.origin.y += dy;
        r = [v clamp:r];
    }
    st.sel = NSIntegralRect(r);
    v.needsDisplay = YES;
}

// --- drawing ----------------------------------------------------------------------------

static void draw_text(NSString *s, NSRect in, NSDictionary *attrs) {
    NSSize sz = [s sizeWithAttributes:attrs];
    [s drawAtPoint:NSMakePoint(NSMidX(in) - sz.width / 2, NSMidY(in) - sz.height / 2) withAttributes:attrs];
}

- (void)drawPill:(NSRect)r text:(NSString *)text fill:(NSColor *)fill {
    [fill setFill];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:7 yRadius:7] fill];
    draw_text(text, r, @{NSFontAttributeName : [NSFont systemFontOfSize:13 weight:NSFontWeightMedium], NSForegroundColorAttributeName : NSColor.whiteColor});
}

- (void)drawRect:(NSRect)dirty {
    MHSelectState *st = self.st;
    NSRect b = self.bounds;
    [[NSColor colorWithWhite:0 alpha:0.45] setFill];
    NSRectFillUsingOperation(b, NSCompositingOperationCopy);
    if (![self mine]) {
        if (st.screen < 0) {
            // Nothing selected yet: say what to do, on every screen.
            NSString *hint = @"Drag to select the area to share. Esc to cancel.";
            NSDictionary *a = @{NSFontAttributeName : [NSFont systemFontOfSize:18 weight:NSFontWeightMedium], NSForegroundColorAttributeName : NSColor.whiteColor};
            NSSize sz = [hint sizeWithAttributes:a];
            NSRect bg = NSInsetRect(NSMakeRect(NSMidX(b) - sz.width / 2, NSMidY(b) - sz.height / 2, sz.width, sz.height), -18, -10);
            [[NSColor colorWithWhite:0.1 alpha:0.8] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:bg xRadius:10 yRadius:10] fill];
            draw_text(hint, bg, a);
        }
        return;
    }
    NSRect s = st.sel;
    // Everything but the selection stays dimmed. The selection is clear, but not
    // entirely: the window takes the clicks there too.
    [[NSColor colorWithWhite:0 alpha:0.004] setFill];
    NSRectFillUsingOperation(s, NSCompositingOperationCopy);

    // Border, dashed like the system's.
    NSBezierPath *border = [NSBezierPath bezierPathWithRect:NSInsetRect(s, 0.5, 0.5)];
    border.lineWidth = 1;
    [[NSColor whiteColor] setStroke];
    [border stroke];
    const CGFloat dash[] = {4, 4};
    [border setLineDash:dash count:2 phase:0];
    [[NSColor colorWithWhite:0 alpha:0.6] setStroke];
    [border stroke];

    // Handles: corners and edge midpoints.
    const CGFloat xs[] = {NSMinX(s), NSMidX(s), NSMaxX(s)}, ys[] = {NSMinY(s), NSMidY(s), NSMaxY(s)};
    for (int i = 0; i < 3; i++)
        for (int j = 0; j < 3; j++) {
            if (i == 1 && j == 1) continue;
            NSRect h = NSMakeRect(xs[i] - kHandle / 2, ys[j] - kHandle / 2, kHandle, kHandle);
            NSBezierPath *c = [NSBezierPath bezierPathWithOvalInRect:h];
            [[NSColor whiteColor] setFill];
            [c fill];
            c.lineWidth = 1;
            [[NSColor colorWithWhite:0 alpha:0.5] setStroke];
            [c stroke];
        }

    // Size in the stream's pixels, at the top-left corner (inside when it won't fit above).
    NSString *size = [NSString stringWithFormat:@"%ld × %ld", (long)lround(NSWidth(s) * self.scale) & ~1L, (long)lround(NSHeight(s) * self.scale) & ~1L];
    NSDictionary *a = @{NSFontAttributeName : [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium], NSForegroundColorAttributeName : NSColor.whiteColor};
    NSSize tsz = [size sizeWithAttributes:a];
    NSRect lab = NSMakeRect(NSMinX(s), NSMaxY(s) + 6, tsz.width + 12, tsz.height + 6);
    if (NSMaxY(lab) > NSMaxY(b)) lab.origin.y = NSMaxY(s) - NSHeight(lab) - 6, lab.origin.x += 6;
    [[NSColor colorWithWhite:0.1 alpha:0.8] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:lab xRadius:5 yRadius:5] fill];
    draw_text(size, lab, a);

    // Toolbar.
    NSRect t = [self toolbarRect];
    [[NSColor colorWithWhite:0.12 alpha:0.92] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:t xRadius:10 yRadius:10] fill];
    [self drawPill:[self cancelRect] text:@"Cancel" fill:[NSColor colorWithWhite:1 alpha:0.18]];
    [self drawPill:[self shareRect] text:@"Share ⏎" fill:NSColor.systemBlueColor];
}
@end

// The display index (as mh_display_id) of `screen`, or -1.
static int display_index(NSScreen *screen) {
    NSNumber *n = screen.deviceDescription[@"NSScreenNumber"];
    if (!n) return -1;
    for (uint32_t i = 0; i < 32; i++) {
        uint32_t did = mh_display_id(i);
        if (!did) break;
        if (did == n.unsignedIntValue) return (int)i;
    }
    return -1;
}

int mh_select_region(uint32_t *display, double *x, double *y, double *w, double *h) {
    @autoreleasepool {
        mh_clear_error();
        if (![NSThread isMainThread]) return mh_fail(MH_ERR_UNSUPPORTED, "the region picker runs on the main thread");
        NSApplication *app = [NSApplication sharedApplication];
        // No Dock icon, but it can take keys (Esc, Return, arrows). Put back after.
        const NSApplicationActivationPolicy policy = app.activationPolicy;
        if (policy == NSApplicationActivationPolicyProhibited) [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        static BOOL launched;
        if (!launched && !app.running) {
            [app finishLaunching];
            launched = YES;
        }

        MHSelectState *st = [MHSelectState new];
        st.screen = -1;
        st.screens = [NSScreen screens];
        st.views = [NSMutableArray array];
        if (st.screens.count == 0) return mh_fail(MH_ERR_UNSUPPORTED, "no screens");
        NSMutableArray<NSWindow *> *windows = [NSMutableArray array];
        for (NSUInteger i = 0; i < st.screens.count; i++) {
            NSScreen *scr = st.screens[i];
            MHSelectWindow *win = [[MHSelectWindow alloc] initWithContentRect:scr.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
            win.releasedWhenClosed = NO;
            win.opaque = NO;
            win.backgroundColor = NSColor.clearColor;
            win.hasShadow = NO;
            win.level = NSScreenSaverWindowLevel;
            win.ignoresMouseEvents = NO;
            win.acceptsMouseMovedEvents = YES;
            win.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorStationary;
            [win setFrame:scr.frame display:NO];
            MHSelectView *v = [[MHSelectView alloc] initWithFrame:NSMakeRect(0, 0, scr.frame.size.width, scr.frame.size.height)];
            v.st = st;
            v.index = (NSInteger)i;
            // What capture will size the region by: the display mode's pixels per point.
            v.scale = scr.backingScaleFactor;
            int di = display_index(scr);
            uint32_t pw = 0, ph = 0;
            if (di >= 0 && mh_display_pixels((uint32_t)di, &pw, &ph) == MH_OK && scr.frame.size.width > 0) v.scale = pw / scr.frame.size.width;
            win.contentView = v;
            [st.views addObject:v];
            [windows addObject:win];
            [win orderFrontRegardless];
        }
        [app activateIgnoringOtherApps:YES];
        // Start on the screen under the pointer, so keys work before the first move.
        NSUInteger first = 0;
        NSPoint mouse = [NSEvent mouseLocation];
        for (NSUInteger i = 0; i < st.screens.count; i++)
            if (NSMouseInRect(mouse, st.screens[i].frame, NO)) first = i;
        [windows[first] makeKeyAndOrderFront:nil];
        [windows[first] makeFirstResponder:st.views[first]];
        [[NSCursor crosshairCursor] set];

        while (!st.done) {
            @autoreleasepool {
                NSEvent *e = [app nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate distantFuture] inMode:NSDefaultRunLoopMode dequeue:YES];
                if (!e) continue;
                // Keys go to the selection whichever overlay window is key.
                if (e.type == NSEventTypeKeyDown) {
                    const NSInteger to = st.screen >= 0 ? st.screen : (NSInteger)first;
                    [st.views[(NSUInteger)to] keyDown:e];
                    continue;
                }
                [app sendEvent:e];
            }
        }

        NSInteger si = st.screen;
        NSRect sel = st.sel;
        for (NSWindow *win in windows) [win orderOut:nil];
        [windows removeAllObjects];
        [[NSCursor arrowCursor] set];
        if (policy == NSApplicationActivationPolicyProhibited) [app setActivationPolicy:policy];
        // Let the window server take the overlay down before capture starts.
        NSDate *until = [NSDate dateWithTimeIntervalSinceNow:0.15];
        for (;;) {
            NSEvent *e = [app nextEventMatchingMask:NSEventMaskAny untilDate:until inMode:NSDefaultRunLoopMode dequeue:YES];
            if (!e) break;
            [app sendEvent:e];
        }

        if (!st.confirmed || si < 0 || NSIsEmptyRect(sel)) return mh_fail(MH_ERR_CLOSED, "no region selected");
        NSScreen *scr = st.screens[si];
        int di = display_index(scr);
        if (di < 0) return mh_fail(MH_ERR_UNSUPPORTED, "the selected screen is not an active display");
        *display = (uint32_t)di;
        *x = NSMinX(sel);
        *y = scr.frame.size.height - NSMaxY(sel); // top-left origin
        *w = NSWidth(sel);
        *h = NSHeight(sel);
        return MH_OK;
    }
}
