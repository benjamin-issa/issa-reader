#import "PageCurlTuning.h"

#if DEBUG
#import <math.h>
#import <objc/runtime.h>
#import <string.h>

static char paperKey;
static char repeatingEdgeTapKey;
static Ivar contentViewIvar;

typedef id (*NewFilter)(id, SEL) __attribute__((ns_returns_retained));
typedef id (*NewAnimation)(id, SEL, id, NSString *, CFTimeInterval, id)
    __attribute__((ns_returns_retained));
static NewFilter originalNewFilter;
static NewAnimation originalNewAnimation;

// UIKit's curl object holds the content view it animates. Scope the tuning to
// an explicitly registered Issa reader view, including if several are open.
static UIView *ReaderViewForCurl(id curl) {
    if (!NSThread.isMainThread || contentViewIvar == NULL) { return nil; }
    id contentView = object_getIvar(curl, contentViewIvar);
    if (![contentView isKindOfClass:UIView.class]) { return nil; }
    for (UIView *view = contentView; view != nil; view = view.superview) {
        if (objc_getAssociatedObject(view, &paperKey) != nil) { return view; }
    }
    return nil;
}

static void SetFilterColor(id filter, NSString *key, CGFloat red, CGFloat green,
                           CGFloat blue, CGFloat alpha, CGFloat strength, CGFloat opacity) {
    UIColor *color = [UIColor colorWithRed:red * strength green:green * strength
                                     blue:blue * strength alpha:alpha * opacity];
    @try {
        [filter setValue:(__bridge id)color.CGColor forKeyPath:key];
    } @catch (NSException *exception) {
        // A UIKit version can keep the curl factory but change its filter inputs.
        if (![exception.name isEqualToString:NSUndefinedKeyException]
            && ![exception.name isEqualToString:NSInvalidArgumentException]) { @throw; }
    }
}

static id TunedFilter(id curl, SEL selector) __attribute__((ns_returns_retained));
static id TunedFilter(id curl, SEL selector) {
    id filter = originalNewFilter(curl, selector);
    UIColor *paper = objc_getAssociatedObject(ReaderViewForCurl(curl), &paperKey);
    CGFloat red, green, blue, alpha;
    if ([paper getRed:&red green:&green blue:&blue alpha:&alpha]) {
        SetFilterColor(filter, @"inputBackColor0", red, green, blue, alpha, 1.00, 0.80);
        SetFilterColor(filter, @"inputBackColor1", red, green, blue, alpha, 0.96, 0.85);
        SetFilterColor(filter, @"inputShadowColor", red, green, blue, alpha, 0.20, 0.40);
    }
    return filter;
}

static id TunedAnimation(id curl, SEL selector, id state, NSString *keyPath,
                         CFTimeInterval duration, id fromValue)
    __attribute__((ns_returns_retained));
static id TunedAnimation(id curl, SEL selector, id state, NSString *keyPath,
                         CFTimeInterval duration, id fromValue) {
    // UIKit sends 400 ms for a tap. The release of a pan has its own duration.
    if (fabs(duration - 0.4) < 0.000001) {
        UIView *view = ReaderViewForCurl(curl);
        if (view != nil) {
            NSNumber *repeating = objc_getAssociatedObject(view, &repeatingEdgeTapKey);
            duration = repeating.boolValue ? 0.125 : 0.25;
        }
    }
    return originalNewAnimation(curl, selector, state, keyPath, duration, fromValue);
}

static void InstallTuning(void) {
    Class curl = NSClassFromString(@"_UIPageCurl");
    if (curl == Nil) { return; }
    Ivar ivar = class_getInstanceVariable(curl, "_contentView");
    if (ivar == NULL || ivar_getTypeEncoding(ivar)[0] != '@') { return; }
    contentViewIvar = ivar;

    Method filter = class_getInstanceMethod(curl, NSSelectorFromString(@"_newCurlFilter"));
    if (filter != NULL && strcmp(method_getTypeEncoding(filter), "@16@0:8") == 0) {
        originalNewFilter = (NewFilter)method_setImplementation(filter, (IMP)TunedFilter);
    }
    Method animation = class_getInstanceMethod(
        curl, NSSelectorFromString(@"_newAnimationForState:withKeyPath:duration:fromValue:"));
    if (animation != NULL && strcmp(method_getTypeEncoding(animation), "@48@0:8@16@24d32@40") == 0) {
        originalNewAnimation = (NewAnimation)method_setImplementation(animation, (IMP)TunedAnimation);
    }
}
#endif

void ISSASetPageCurlPaper(UIView *view, UIColor *paper) {
#if DEBUG
    static dispatch_once_t once;
    dispatch_once(&once, ^{ InstallTuning(); });
    objc_setAssociatedObject(view, &paperKey, paper, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (paper == nil) { ISSASetPageCurlRepeatingEdgeTap(view, NO); }
#else
    (void)view;
    (void)paper;
#endif
}

void ISSASetPageCurlRepeatingEdgeTap(UIView *view, BOOL repeating) {
#if DEBUG
    objc_setAssociatedObject(view, &repeatingEdgeTapKey, repeating ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
#else
    (void)view;
    (void)repeating;
#endif
}
