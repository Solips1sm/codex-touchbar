#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>

static NSString *const CodexBundle = @"com.openai.codex";
static id Attr(AXUIElementRef element, CFStringRef key) {
    if (!element) return nil;
    CFTypeRef result = NULL;
    AXError error = AXUIElementCopyAttributeValue(element, key, &result);
    return error == kAXErrorSuccess && result ? CFBridgingRelease(result) : nil;
}

static BOOL Same(id a, id b) { return a && b && CFEqual((__bridge CFTypeRef)a, (__bridge CFTypeRef)b); }
static NSString *Role(id e) { return Attr((__bridge AXUIElementRef)e, kAXRoleAttribute); }
static NSString *Label(id e) {
    AXUIElementRef ax = (__bridge AXUIElementRef)e;
    id value = Attr(ax, kAXDescriptionAttribute);
    if (![value isKindOfClass:NSString.class] || ![value length]) value = Attr(ax, kAXTitleAttribute);
    return [value isKindOfClass:NSString.class] ? [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : @"";
}
static BOOL Enabled(id e) {
    return [Attr((__bridge AXUIElementRef)e, kAXEnabledAttribute) boolValue] &&
        ![Attr((__bridge AXUIElementRef)e, kAXHiddenAttribute) boolValue];
}
static pid_t FrontPID(void) {
    NSRunningApplication *app = NSWorkspace.sharedWorkspace.frontmostApplication;
    return [app.bundleIdentifier isEqualToString:CodexBundle] ? app.processIdentifier : 0;
}

@interface BarSnapshot : NSObject
@property pid_t pid;
@property(strong) id app, window, dictate, stop, recordSend, queue;
@property(copy) NSString *title;
@property BOOL question, recording;
@end
@implementation BarSnapshot @end

static NSArray *Children(id node) {
    id list = Attr((__bridge AXUIElementRef)node, kAXChildrenAttribute);
    return [list isKindOfClass:NSArray.class] ? list : @[];
}
static BOOL InternalWeb(id node) {
    if (![Role(node) isEqualToString:@"AXWebArea"]) return NO;
    id raw = Attr((__bridge AXUIElementRef)node, kAXURLAttribute);
    NSString *url = [raw isKindOfClass:NSString.class] ? raw : [raw description];
    return ![url hasPrefix:@"http://"] && ![url hasPrefix:@"https://"];
}
static BOOL HasClass(id node, NSString *name) {
    id classes = Attr((__bridge AXUIElementRef)node, kAXDOMClassListAttribute);
    return [classes isKindOfClass:NSArray.class] && [classes containsObject:name];
}

// Bounded native accessibility traversal. Dynamic composer buttons are read from AX,
// never inferred from a screen coordinate or browser implementation detail.
static void Walk(id node, id window, BOOL inCodexWeb, NSUInteger depth, NSUInteger *visited, BOOL *complete,
                 NSMutableArray *dictates, NSMutableArray *stops,
                 NSMutableArray *sends, NSMutableArray *queues, NSMutableArray *webAreas) {
    if (!node || depth > 56 || !*complete) return;
    if (++*visited > 2400) { *complete=NO; return; }
    NSString *role = Role(node);
    if ([role isEqualToString:@"AXWebArea"]) {
        if (inCodexWeb || !InternalWeb(node)) return;
        inCodexWeb = YES;
        [webAreas addObject:node];
    }
    if ([role isEqualToString:(__bridge NSString *)kAXButtonRole]) {
        if (inCodexWeb && Same(Attr((__bridge AXUIElementRef)node,kAXWindowAttribute), window) && Enabled(node)) {
            NSString *label = Label(node);
            if ([label isEqualToString:@"Dictate"]) [dictates addObject:node];
            else if ([label isEqualToString:@"Stop dictation"]) [stops addObject:node];
            else if ([label isEqualToString:@"Transcribe and send"]) [sends addObject:node];
            else if ([label caseInsensitiveCompare:@"Queue"] == NSOrderedSame ||
                     [label caseInsensitiveCompare:@"Queue message"] == NSOrderedSame ||
                     [label caseInsensitiveCompare:@"Add to queue"] == NSOrderedSame)
                [queues addObject:node];
        }
        return;
    }
    if ([role isEqualToString:(__bridge NSString *)kAXStaticTextRole] ||
        [role isEqualToString:(__bridge NSString *)kAXTextAreaRole] ||
        [role isEqualToString:(__bridge NSString *)kAXImageRole] ||
        [role isEqualToString:@"AXLink"] ||
        [role isEqualToString:(__bridge NSString *)kAXMenuRole] ||
        [role isEqualToString:(__bridge NSString *)kAXListRole] ||
        [role isEqualToString:(__bridge NSString *)kAXTableRole] ||
        [role isEqualToString:(__bridge NSString *)kAXSheetRole] ||
        [role isEqualToString:@"AXDialog"]) return;
    for (id child in Children(node))
        Walk(child, window, inCodexWeb, depth + 1, visited, complete, dictates, stops, sends, queues, webAreas);
}

static BOOL QuestionAnswerButton(id button) {
    id parent = Attr((__bridge AXUIElementRef)button, kAXParentAttribute);
    if (![Role(parent) isEqualToString:(__bridge NSString *)kAXGroupRole]) return NO;
    id classes = Attr((__bridge AXUIElementRef)parent, kAXDOMClassListAttribute);
    BOOL answerGroup = [classes isKindOfClass:NSArray.class] &&
        [classes containsObject:@"flex"] && [classes containsObject:@"flex-col"] &&
        [classes containsObject:@"overflow-hidden"];
    if (!answerGroup) return NO;
    id ancestor = parent;
    for (NSUInteger i=0; i<8 && ancestor; i++) {
        if (HasClass(ancestor, @"composer-question-open")) return YES;
        ancestor = Attr((__bridge AXUIElementRef)ancestor, kAXParentAttribute);
    }
    return NO;
}

static BarSnapshot *Snapshot(void) {
    if (!AXIsProcessTrusted()) return nil;
    pid_t pid = FrontPID();
    if (!pid) return nil;
    id app = CFBridgingRelease(AXUIElementCreateApplication(pid));
    AXUIElementSetMessagingTimeout((__bridge AXUIElementRef)app, .035);
    id window = Attr((__bridge AXUIElementRef)app, kAXFocusedWindowAttribute);
    if (!window || [Attr((__bridge AXUIElementRef)window, kAXModalAttribute) boolValue]) return nil;

    NSMutableArray *dictates=[NSMutableArray array], *stops=[NSMutableArray array],
        *sends=[NSMutableArray array], *queues=[NSMutableArray array], *web=[NSMutableArray array];
    NSUInteger visited=0;
    BOOL complete=YES;
    Walk(window,window,NO,0,&visited,&complete,dictates,stops,sends,queues,web);
    if (!complete) return nil;
    BarSnapshot *s=[BarSnapshot new]; s.pid=pid; s.app=app; s.window=window; s.title=@"";
    for (id area in web) {
        NSString *title=Attr((__bridge AXUIElementRef)area,kAXTitleAttribute);
        if ([title hasSuffix:@" - Codex"]) title=[title substringToIndex:title.length-8];
        else if ([title hasSuffix:@" — Codex"]) title=[title substringToIndex:title.length-8];
        if (title.length && !s.title.length) s.title=title;
        id focused=Attr((__bridge AXUIElementRef)app,kAXFocusedUIElementAttribute);
        id parent=focused;
        for (NSUInteger i=0;i<48 && parent;i++,parent=Attr((__bridge AXUIElementRef)parent,kAXParentAttribute))
            if (Same(parent,area)) { s.title=title ?: @""; break; }
    }
    s.recording=stops.count>0;
    if (s.recording) {
        if (stops.count!=1) return s;
        id stop=stops.firstObject;
        id group=Attr((__bridge AXUIElementRef)stop,kAXParentAttribute);
        id candidate=nil; NSUInteger count=0;
        for (id button in sends)
            if (Same(Attr((__bridge AXUIElementRef)button,kAXParentAttribute),group)) { candidate=button; count++; }
        s.stop=stop;
        if (count==1) s.recordSend=candidate;
        return s;
    }
    id target=nil; NSUInteger best=0, ties=0;
    for (id button in dictates) {
        BOOL question=QuestionAnswerButton(button);
        NSUInteger rank=question ? 2 : 1;
        if (rank>best) { best=rank; target=button; ties=1; }
        else if (rank==best) ties++;
    }
    if (target && ties==1) {
        s.dictate=target; s.question=QuestionAnswerButton(target);
        id group=Attr((__bridge AXUIElementRef)target,kAXParentAttribute);
        NSUInteger matches=0;
        for (id button in queues)
            if (Same(Attr((__bridge AXUIElementRef)button,kAXParentAttribute),group)) { s.queue=button; matches++; }
        if (matches!=1) s.queue=nil;
    }
    return s;
}

static BOOL Unchanged(BarSnapshot *s, id button, NSString *label) {
    return s && s.pid==FrontPID() &&
        Same(Attr((__bridge AXUIElementRef)s.app,kAXFocusedWindowAttribute),s.window) &&
        Same(Attr((__bridge AXUIElementRef)button,kAXWindowAttribute),s.window) &&
        [Role(button) isEqualToString:(__bridge NSString *)kAXButtonRole] &&
        Enabled(button) && [Label(button) isEqualToString:label] &&
        ![Attr((__bridge AXUIElementRef)s.window,kAXModalAttribute) boolValue];
}

static BOOL Frame(id button, CGRect *rect) {
    id position=Attr((__bridge AXUIElementRef)button,kAXPositionAttribute);
    id size=Attr((__bridge AXUIElementRef)button,kAXSizeAttribute);
    CGPoint point; CGSize dimensions;
    if (!position || !size ||
        !AXValueGetValue((__bridge AXValueRef)position,kAXValueCGPointType,&point) ||
        !AXValueGetValue((__bridge AXValueRef)size,kAXValueCGSizeType,&dimensions) ||
        !isfinite(point.x) || !isfinite(point.y) || dimensions.width<2 || dimensions.height<2)
        return NO;
    *rect=CGRectMake(point.x,point.y,dimensions.width,dimensions.height);
    return YES;
}

static BOOL VerifiedClick(BarSnapshot *s, id button, NSString *label) {
    if (!Unchanged(s,button,label) || CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState,kCGMouseButtonLeft))
        return NO;
    CGRect rect;
    if (!Frame(button,&rect)) return NO;
    CGPoint point=CGPointMake(CGRectGetMidX(rect),CGRectGetMidY(rect));
    AXUIElementRef system=AXUIElementCreateSystemWide();
    AXUIElementSetMessagingTimeout(system,.04);
    AXUIElementRef hit=NULL;
    AXError error=AXUIElementCopyElementAtPosition(system,point.x,point.y,&hit);
    CFRelease(system);
    if (error!=kAXErrorSuccess || !hit) { if (hit) CFRelease(hit); return NO; }
    BOOL matches=NO;
    id node=CFBridgingRelease(hit);
    for (NSUInteger depth=0;node && depth<6;depth++) {
        if (Same(node,button)) { matches=YES; break; }
        if ([Role(node) isEqualToString:(__bridge NSString *)kAXButtonRole]) return NO;
        node=Attr((__bridge AXUIElementRef)node,kAXParentAttribute);
    }
    if (!matches || !Unchanged(s,button,label)) return NO;
    CGRect current;
    if (!Frame(button,&current) || !CGRectEqualToRect(rect,current) ||
        CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState,kCGMouseButtonLeft))
        return NO;

    CGEventRef pointer=CGEventCreate(NULL);
    if (!pointer) return NO;
    CGPoint original=CGEventGetLocation(pointer);
    CFRelease(pointer);
    CGEventRef down=CGEventCreateMouseEvent(NULL,kCGEventLeftMouseDown,point,kCGMouseButtonLeft);
    CGEventRef up=CGEventCreateMouseEvent(NULL,kCGEventLeftMouseUp,point,kCGMouseButtonLeft);
    if (!down || !up) { if (down) CFRelease(down); if (up) CFRelease(up); return NO; }
    CGEventSetIntegerValueField(down,kCGMouseEventClickState,1);
    CGEventSetIntegerValueField(up,kCGMouseEventClickState,1);
    CGEventSetFlags(down,0); CGEventSetFlags(up,0);
    CGEventPost(kCGSessionEventTap,down);
    CGEventPost(kCGSessionEventTap,up);
    CFRelease(down); CFRelease(up);
    usleep(12000);
    pointer=CGEventCreate(NULL);
    if (pointer) {
        CGPoint currentPointer=CGEventGetLocation(pointer);
        CFRelease(pointer);
        if (fabs(currentPointer.x-point.x)<2 && fabs(currentPointer.y-point.y)<2)
            CGWarpMouseCursorPosition(original);
    }
    return YES;
}

// Call once during app startup on the main thread. macOS owns the consent prompt.
void BarStart(void) {
    @autoreleasepool {
        NSDictionary *options=@{(__bridge NSString *)kAXTrustedCheckOptionPrompt:@YES};
        (void)AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options);
    }
}

NSDictionary *BarState(void) {
    @autoreleasepool {
        BarSnapshot *s=Snapshot();
        BOOL dictate=s && !s.recording && s.dictate && Unchanged(s,s.dictate,@"Dictate");
        BOOL queue=s && (s.recording ? s.recordSend!=nil : s.queue && Unchanged(s,s.queue,Label(s.queue)));
        return @{@"title":s.title ?: @"", @"canDictate":@(dictate),
                 @"canQueue":@(queue), @"recording":@(s.recording)};
    }
}

void BarCommand(NSString *action) {
    @autoreleasepool {
        BarSnapshot *s=Snapshot();
        if (!s || ![action isKindOfClass:NSString.class]) return;
        id button=nil; NSString *label=nil;
        if ([action isEqualToString:@"dictate"] && !s.recording) { button=s.dictate; label=@"Dictate"; }
        else if ([action isEqualToString:@"finish"] && s.recording) { button=s.stop; label=@"Stop dictation"; }
        else if ([action isEqualToString:@"recordSend"] && s.recording) { button=s.recordSend; label=@"Transcribe and send"; }
        else if ([action isEqualToString:@"queue"] && !s.recording) { button=s.queue; label=Label(button); }
        if (!button || !label.length || !Unchanged(s,button,label)) return;
        VerifiedClick(s,button,label);
    }
}
