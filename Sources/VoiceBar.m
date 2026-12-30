#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <sys/stat.h>

extern void UpdateCapsPulse(BOOL waiting);
extern void StopCapsPulse(void);
extern void UpdateKeyboardPulse(BOOL eligible);
extern NSDictionary *BarCatalog(void);
extern void BarSystemControls(NSView *, NSButton *);

@interface NSTouchBarItem (VoiceBar)
+ (void)addSystemTrayItem:(NSTouchBarItem *)item;
@end
@interface NSTouchBar (VoiceBar)
+ (void)presentSystemModalTouchBar:(NSTouchBar *)bar placement:(NSInteger)placement systemTrayItemIdentifier:(NSString *)key;
+ (void)dismissSystemModalTouchBar:(NSTouchBar *)bar;
@end

static NSString *const launcher = @"io.github.solips1sm.codex-touchbar.launch";
static NSString *const bundle = @"com.openai.codex";
extern void BarStart(void);
extern NSDictionary *BarState(void);
extern void BarCommand(NSString *action);
extern void MeterSetActive(BOOL active, void (^sample)(CGFloat));
static NSURL *appURL;
static dispatch_queue_t controlIO;
static double now(void) { return CACurrentMediaTime(); }
static void command(NSString *action) {
    double start=now();
    dispatch_async(controlIO, ^{
        if (now()-start < .6) BarCommand(action);
    });
}
static NSImage *symbol(NSString *name) {
    return name.length ? [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil] : nil;
}
static NSString *const lastList = @"LastList";
static const CGFloat slot = 116;
enum { WaveBars = 35 };

static NSColor *ink(unsigned rgb) {
    return [NSColor colorWithSRGBRed:(rgb>>16)/255. green:((rgb>>8)&255)/255. blue:(rgb&255)/255. alpha:1];
}

static void surface(NSRect box,CGFloat radius,NSColor *color,BOOL pressed) {
    [(pressed ? [color blendedColorWithFraction:.25 ofColor:NSColor.grayColor] : color) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:box xRadius:radius yRadius:radius] fill];
}

// Keep symbols and labels optically centered as a single unit.
static void legend(NSRect box,NSString *title,NSImage *icon,CGFloat side,NSColor *color,NSFont *font) {
    NSMutableParagraphStyle *line=[NSMutableParagraphStyle new];
    line.lineBreakMode=NSLineBreakByTruncatingTail;
    NSDictionary *style=@{NSFontAttributeName:font,NSForegroundColorAttributeName:color,NSParagraphStyleAttributeName:line};
    CGFloat gap=icon && title.length ? 5 : 0, lead=icon ? side+gap : 0;
    CGFloat available=NSWidth(box)-lead-10;
    NSSize size=[title sizeWithAttributes:style];
    if (size.width>available) {
        // Prefer a complete word where it still uses most of the key.
        NSString *prefix=title;
        while (prefix.length) {
            NSRange last=[prefix rangeOfString:@" " options:NSBackwardsSearch];
            if (last.location==NSNotFound) break;
            prefix=[prefix substringToIndex:last.location];
            CGFloat w=[prefix sizeWithAttributes:style].width;
            if (w<=available) {
                if (w>=available*.68) { title=prefix; size.width=w; }
                break;
            }
        }
    }
    CGFloat width=MAX(0,MIN(available,ceil(size.width)));
    CGFloat x=round(NSMidX(box)-(width+lead)*.5);
    if (icon) {
        NSSize s=icon.size;
        CGFloat scale=side/MAX(1,MAX(s.width,s.height));
        NSRect target=NSMakeRect(x+(side-s.width*scale)/2,NSMidY(box)-s.height*scale/2,s.width*scale,s.height*scale);
        CGContextRef ctx=NSGraphicsContext.currentContext.CGContext;
        CGContextBeginTransparencyLayer(ctx,NULL);
        [icon drawInRect:target];
        [color setFill];
        NSRectFillUsingOperation(target,NSCompositingOperationSourceIn);
        CGContextEndTransparencyLayer(ctx);
    }
    if (title.length) [title drawInRect:NSMakeRect(x+lead,round(NSMidY(box)-size.height/2),width,ceil(size.height)+1) withAttributes:style];
}

// The highlight brightens symmetrically inside the glyphs. Its center
// and the text layout stay fixed throughout the pulse.
static void pulseText(NSRect box, NSColor *accent, CGFloat strength, double wave, void (^paint)(void)) {
    if (!strength) { paint(); return; }
    CGContextRef c=NSGraphicsContext.currentContext.CGContext;
    CGFloat zoom=1-.095*strength*(1-wave);
    CGFloat cx=NSMidX(box), cy=NSMidY(box);
    CGContextSaveGState(c);
    CGContextConcatCTM(c,CGAffineTransformMake(zoom,0,0,zoom,cx*(1-zoom),cy*(1-zoom)));
    CGContextSetAlpha(c,1-strength*.08*(1-cos(now()*8*M_PI)));
    CGContextBeginTransparencyLayer(c,NULL);
    paint();
    CGContextSetBlendMode(c,kCGBlendModeSourceAtop);
    CGContextSetAlpha(c,strength*wave*wave);
    NSColor *light=[accent blendedColorWithFraction:.24 ofColor:NSColor.whiteColor];
    NSGradient *shine=[[NSGradient alloc] initWithColors:@[accent,light,NSColor.whiteColor,light,accent]];
    [shine drawFromPoint:NSMakePoint(NSMinX(box),cy) toPoint:NSMakePoint(NSMaxX(box),cy) options:0];
    CGContextEndTransparencyLayer(c);
    CGContextRestoreGState(c);
}

// Animate the presentation only. Hit targets and the scrubber stay still.
static void settle(NSView *view) {
    if (!view.layer || NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) return;
    CABasicAnimation *fade=[CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue=@.63; fade.toValue=@1;
    fade.duration=.14;
    fade.timingFunction=[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [view.layer addAnimation:fade forKey:@"settle"];
}

@interface BarKey : NSButton {
    CGFloat _bars[WaveBars];
}
@property BOOL pending, missed;
- (void)sample:(CGFloat)value;

@end
@implementation BarKey
- (void)sample:(CGFloat)value {
    if (!self.bezelColor) { memset(_bars,0,sizeof _bars); return; }
    if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) return;
    if (value==0 && !memcmp(_bars,(CGFloat[WaveBars]){0},sizeof _bars)) return;
    memmove(_bars,_bars+1,sizeof _bars-sizeof(CGFloat));
    _bars[WaveBars-1]=MIN(1,value*1.6);
    self.needsDisplay=YES;
}
- (void)drawRect:(NSRect)dirty {
    NSString *key=self.identifier;
    BOOL speak=[key isEqual:@"speak"], arrow=[key isEqual:@"queue"];
    BOOL chosen=self.bezelColor!=nil;
    NSColor *fg=ink(self.enabled ? 0xf4f6f8 : 0x777e88);
    NSRect r=self.bounds;
    [NSColor.blackColor setFill]; NSRectFill(r);
    if (speak || arrow) surface(r,15,ink(0x181b1f),self.highlighted);
    else if (self.highlighted || chosen) fg=NSColor.controlAccentColor;
    if (_pending) fg=NSColor.controlAccentColor;
    if (_missed) fg=NSColor.systemOrangeColor;
    if (speak && chosen && !_pending && !_missed) {
        [ink(0xff4858) setFill];
        BOOL reduced=NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
        for (int i=0;i<WaveBars;i++) {
            CGFloat h=2.5+18*(reduced ? .22 : _bars[i]);
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(NSMidX(r)-1+(i-WaveBars/2)*4,15-h/2,2,h) xRadius:1 yRadius:1] fill];
        }
        return;
    }
    if ([key isEqual:@"dot"] && self.title.length) {
        fg=self.highlighted ? NSColor.whiteColor : ink(0xffce32);
        NSFont *font=[NSFont systemFontOfSize:9.5 weight:NSFontWeightBlack];
        NSDictionary *style=@{NSFontAttributeName:font,NSForegroundColorAttributeName:fg};
        NSSize size=[self.title sizeWithAttributes:style];
        NSPoint origin=NSMakePoint(round(NSWidth(r)-size.width)*.5+.5,
            round(NSHeight(r)-size.height)*.5+(NSGraphicsContext.currentContext.isFlipped ? .5 : -.5));
        BOOL animate=!self.highlighted && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
        pulseText(r,fg,animate,.5-.5*cos(now()*2*M_PI/1.5),^{
            [self.title drawAtPoint:origin withAttributes:style];
        });
        return;
    }
    if ([key isEqual:@"dot"] && self.image && !self.image.isTemplate) {
        CGFloat side=self.highlighted ? 14 : 16;
        [self.image drawInRect:NSMakeRect(NSMidX(r)-side/2,NSMidY(r)-side/2,side,side)
                      fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
        return;
    }
    NSImage *glyph=speak && !self.enabled && !_pending && !chosen && !_missed ? symbol(@"mic.slash.fill") : _missed ? symbol(@"exclamationmark.circle") : _pending ? symbol(@"ellipsis") : self.image;
    legend(r,self.title,glyph,arrow ? 21 : speak ? 19 : [key isEqual:@"controls"] ? 18 : [key isEqual:@"expand"] ? 12:15,fg,
           [NSFont systemFontOfSize:[NSFont systemFontSizeForControlSize:NSControlSizeMini] weight:NSFontWeightSemibold]);
}
- (void)highlight:(BOOL)flag { BOOL release=self.highlighted && !flag; [super highlight:flag]; if (release) settle(self); self.needsDisplay=YES; }
@end

static CGFloat smoothstep(CGFloat start, CGFloat end, CGFloat value) {
    CGFloat u=MIN(1,MAX(0,(value-start)/(end-start)));
    return u*u*(3-2*u);
}

static NSUInteger priority(NSString *status) {
    if ([status isEqual:@"Question"]) return 0;
    if ([status isEqual:@"Done"]) return 2;
    return 3;
}

@interface Entry : NSScrubberItemView
@property(copy) NSString *text;
@property BOOL current, pinned, pending, linked;
@property double attentionSince;
@property(copy) NSString *icon;
@property(copy) NSString *status;
@end
@implementation Entry
- (void)drawRect:(NSRect)dirty {
    [NSColor.blackColor setFill]; NSRectFill(self.bounds);
    NSColor *fg=self.highlighted ? NSColor.controlAccentColor :
        ink(_current ? 0xffffff : 0xbec4cc);
    double age=_attentionSince ? NSDate.date.timeIntervalSince1970-_attentionSince : -1;
    int stage=(age<120 || NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) ? 0 :
              age<240 ? 1 : age<360 ? 2 : 3;
    double phase=fmod(now()/(stage==1 ? 1.45 : stage==2 ? 1.12 : .96),1.);
    CGFloat wave=.5-.5*cos(phase*2*M_PI);
    CGFloat kick=pow(wave,3);
    CGFloat scale=stage==1 ? 1+.48*kick : stage==2 ? .96+.89*kick : stage==3 ? 1.13+1.02*kick : 1;
    if ([_status isEqual:@"Question"]) scale=MIN(1.48,scale);
    BOOL marked=_status && ![_status isEqual:@"Unknown"];
    NSRect title=_current ? self.bounds : NSOffsetRect(self.bounds,0,self.isFlipped ? 1 : -1);
    if (marked && _current) title=NSInsetRect(title,15,0);
    else if (marked) title.size.width-=15;
    if (_pinned && _icon.length) {
        NSRect badge;
        NSDivideRect(title,&badge,&title,12,NSMinXEdge);
        // The pin remains visible alongside a custom symbol.
        legend(NSInsetRect(badge,-4,0),@"",symbol(@"pin.fill"),8,fg,[NSFont systemFontOfSize:8]);
    }
    NSColor *accent=[_status isEqual:@"Done"] ? NSColor.controlAccentColor : ink(0x40e780);
    CGFloat size=[NSFont systemFontSizeForControlSize:NSControlSizeMini];
    CGContextRef ctx=NSGraphicsContext.currentContext.CGContext;
    if (stage==3) {
        // Fit once and pulse around the center. Reflowing each frame can
        // make the last word blink in and out at the truncation boundary.
        CGFloat available=NSWidth(title)-10-((_icon.length || _pinned) ? 16 : 0);
        CGFloat width=[_text sizeWithAttributes:@{NSFontAttributeName:[NSFont systemFontOfSize:size weight:_current ? NSFontWeightBold : NSFontWeightMedium]}].width;
        size*=MAX(1,MIN(1.33,(available-1)/MAX(1,width)));
    }
    NSFont *font=[NSFont systemFontOfSize:size weight:_current ? NSFontWeightBold : NSFontWeightMedium];
    pulseText(title,accent,self.highlighted || _pending ? 0 : stage/3.,wave,^{
        legend(title,self.text,symbol(self.icon ?: (self.pinned ? @"pin.fill" : nil)),11,fg,font);
    });
    if (_pending) {
        [NSColor.controlAccentColor setFill];
        NSRect line=NSMakeRect(NSMidX(self.bounds)-8,self.isFlipped ? NSHeight(self.bounds)-3 : 1,16,2);
        [[NSBezierPath bezierPathWithRoundedRect:line xRadius:1 yRadius:1] fill];
    }
    if (!marked) return;
    // Same optical center for every state, independent of title weight and width.
    CGFloat x=NSMaxX(self.bounds)-9, y=NSMidY(self.bounds);
    if (stage && !_pending) {
        CGFloat radius=4+4*wave;
        [[accent colorWithAlphaComponent:(.18+.12*stage)*(1-wave)] setStroke];
        NSBezierPath *pulse=[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x-radius,y-radius,2*radius,2*radius)];
        pulse.lineWidth=1.25;
        [pulse stroke];
    }
    if (_linked && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
        // The round stroke starts as the dot. Extend the shaft before unfolding its tip.
        double t=fabs(fmod(now(),4.)-2.);
        CGFloat travel=smoothstep(.98,.31,t);
        if (travel>0) {
            BOOL question=[_status isEqual:@"Question"];
            CGFloat head=smoothstep(.52,.96,travel);
            CGFloat radius=(question ? 4.75 : 3)*scale;
            CGFloat r=radius+(.94-radius)*smoothstep(0,.9,travel);
            CGFloat tip=x+5.7*travel;
            NSBezierPath *path=[NSBezierPath bezierPath];
            path.lineCapStyle=NSLineCapStyleRound;
            path.lineJoinStyle=NSLineJoinStyleRound;
            path.lineWidth=2*r;
            [path moveToPoint:NSMakePoint(x-5.4*travel,y)];
            [path lineToPoint:NSMakePoint(tip,y)];
            if (head>0) {
                [path moveToPoint:NSMakePoint(tip-4.35*head,y-4.15*head)];
                [path lineToPoint:NSMakePoint(tip,y)];
                [path lineToPoint:NSMakePoint(tip-4.35*head,y+4.15*head)];
            }
            [accent setStroke]; [path stroke];
            if (question && travel<.25) {
                CGContextSaveGState(ctx);
                CGContextSetAlpha(ctx,1-smoothstep(0,.25,travel));
                CGContextBeginTransparencyLayer(ctx,NULL);
                [NSColor.blackColor setFill];
                CGFloat core=3.6*scale;
                [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x-core,y-core,2*core,2*core)] fill];
                legend(NSMakeRect(x-8,y-8,16,16),@"",symbol(@"questionmark.circle.fill"),11*scale,accent,[NSFont systemFontOfSize:10]);
                CGContextEndTransparencyLayer(ctx);
                CGContextRestoreGState(ctx);
            }
            return;
        }
    }
    if ([_status isEqual:@"Working"]) {
        NSBezierPath *ring=[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x-3,y-3,6,6)];
        ring.lineWidth=1;
        [ink(0xf1f4fa) setStroke]; [ring stroke];
    } else if ([_status isEqual:@"Done"]) {
        [accent setFill];
        CGFloat r=3*scale;
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x-r,y-r,2*r,2*r)] fill];
    } else if ([_status isEqual:@"Question"]) {
        legend(NSMakeRect(x-8,y-8,16,16),@"",symbol(@"questionmark.circle.fill"),11*scale,
               ink(0x40e780),[NSFont systemFontOfSize:10]);
    }
}
- (void)setHighlighted:(BOOL)highlighted { [super setHighlighted:highlighted]; self.needsDisplay=YES; }
@end

static const double rootStart=150;

// Stable pixel locations. Only brightness changes once a branch is revealed.
static void drawRoots(Entry *lead, CGFloat x, NSSize size) {
    if (!lead.attentionSince || lead.pending || NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) return;
    double age=NSDate.date.timeIntervalSince1970-lead.attentionSince;
    if (age<rootStart || priority(lead.status)>=3) return;
    CGFloat reach=MIN(size.width*.5,size.width-x)*MAX(0,MIN(1,(age-rootStart-30)/180));
    CGFloat mid=size.height*.5;
    NSColor *accent=[lead.status isEqual:@"Question"] ? ink(0x40e780) : NSColor.controlAccentColor;
    CGContextRef c=NSGraphicsContext.currentContext.CGContext;
    CGContextSaveGState(c);
    CGContextSetFillColorWithColor(c,accent.CGColor);
    double clock=now();
    uint32_t seed=137;
    CGFloat front=MIN(x+9,12+x*(age-rootStart)/30);
    // Jitter one fixed pixel per cell. Keep the status glyph clear and
    // soften the field through the label without cutting a hole around it.
    for (int i=0;i<28*7;i++) {
        seed=seed*1664525u+1013904223u;
        CGFloat px=(i%28+.22+.56*(seed&65535)/65536.)*(x+9)/28;
        CGFloat py=(i/28+.25+.5*(seed>>16)/65536.)*size.height/7;
        if (px>front || hypot(px-x,py-mid)<9) continue;
        CGFloat light=.5+.5*sin(clock*(4+i%9)+seed*.003);
        CGFloat side=i%9 ? 1 : 1.5;
        CGFloat density=.22+.72*smoothstep(5,12,fabs(py-mid));
        CGContextSetAlpha(c,density*(.32+.68*light*light)*smoothstep(0,5,front-px));
        CGContextFillRect(c,CGRectMake(round(2*px-side)*.5,round(2*py-side)*.5,side,side));
    }
    for (int side=-1;side<=1;side+=2) {
        for (int branch=0;branch<7;branch++) {
            CGFloat start=branch ? 8+32*(branch-1)+side*3 : 0;
            CGFloat length=branch ? 42+branch*13+side*6 : size.width*.5;
            for (CGFloat j=0;j<length && start+j<reach;j+=branch ? 4.7 : 2.8) {
                CGFloat d=start+j,t=j/length;
                CGFloat y=11.2+1.05*sin(d*.047);
                if (branch) y+=((branch%2 ? 9.1 : 13.65)-y)*(2*t-t*t);
                double phase=d*17.53+side*branch*41.7;
                CGFloat pixel=sin(phase)>.55 ? 1.5 : 1;
                CGFloat flicker=.63+.34*sin(clock*(8+4*cos(phase))+phase);
                CGContextSetAlpha(c,flicker*(1-.45*t)*MIN(1,(reach-d)/6));
                CGContextFillRect(c,CGRectMake(round(2*(x+d)-pixel)*.5,round(2*(mid+side*y)-pixel)*.5,pixel,pixel));
            }
        }
    }
    CGContextRestoreGState(c);
}

@interface RootFlow : NSView
@property(weak) NSScrubber *strip;
@end
@implementation RootFlow
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)drawRect:(NSRect)dirty {
    NSRectFillUsingOperation(dirty,NSCompositingOperationClear);
    if (!_strip.numberOfItems) return;
    Entry *lead=(Entry *)[_strip itemViewForItemAtIndex:0];
    if (!lead.superview) return;
    NSRect cell=[self convertRect:lead.bounds fromView:lead];
    if (NSMinX(cell)<-.5) return;
    drawRoots(lead,NSMaxX(cell)-9,self.bounds.size);
}
@end

@interface VoiceBar : NSObject <NSApplicationDelegate,NSTouchBarDelegate,NSScrubberDataSource,NSScrubberFlowLayoutDelegate,NSGestureRecognizerDelegate> {
    NSTouchBar *_bar;
    NSCustomTouchBarItem *_tray;
    NSView *_row, *_home, *_list, *_panel;
    BarKey *_controls, *_dot;
    NSScrubber *_strip;
    RootFlow *_roots;
    NSView *_options, *_chatMenu, *_projectMenu;
    NSDictionary *_targetRow;
    NSMutableArray *_pins;
    NSMutableDictionary *_labels, *_icons;
    BarKey *_speak, *_queue;
    NSRange _visible;
    NSDictionary *_resolvedCatalog;
    NSString *_resolvedTitle, *_resolvedID;
    NSDictionary *_catalog, *_state;
    NSArray *_items;
    NSString *_page, *_selected, *_requested, *_previous;
    BOOL _shown, _expanded, _editing, _updating, _starting, _tracking, _away, _stale;
    double _started, _lastPress;
    NSTimer *_motion;
    dispatch_source_t _poll;
    dispatch_queue_t _navigation;
}
@end

@implementation VoiceBar
- (BarKey *)button:(NSView *)parent x:(CGFloat)x width:(CGFloat)width title:(NSString *)title image:(NSString *)icon action:(NSString *)action label:(NSString *)label {
    BarKey *b=[[BarKey alloc] init];
    b.title=title; b.target=self; b.action=@selector(tap:); b.bordered=NO;
    b.identifier=action;
    b.bezelStyle=NSBezelStyleRounded;
    b.font=[NSFont systemFontOfSize:14 weight:NSFontWeightMedium];
    b.image=symbol(icon);
    b.imagePosition=title.length ? NSImageLeading : NSImageOnly;
    b.frame=NSMakeRect(x,0,width,30);
    b.wantsLayer=YES;
    [b setAccessibilityLabel:label];
    [parent addSubview:b];
    return b;
}
- (void)applicationWillTerminate:(NSNotification *)note {
    StopCapsPulse();
    UpdateKeyboardPulse(NO);
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    appURL=[NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:bundle] ?: [NSURL fileURLWithPath:@"/Applications/ChatGPT.app"];
    controlIO=dispatch_queue_create("voice.commands",dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_USER_INTERACTIVE,0));
    _navigation=dispatch_queue_create("voice.navigation",dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_USER_INITIATED,0));
    void *lib=dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation",RTLD_NOW);
    void (*closeBox)(bool)=lib?dlsym(lib,"DFRSystemModalShowsCloseBoxWhenFrontMost"):NULL;
    void (*present)(CFStringRef,bool)=lib?dlsym(lib,"DFRElementSetControlStripPresenceForIdentifier"):NULL;
    if (closeBox) closeBox(false);
    _tray=[[NSCustomTouchBarItem alloc] initWithIdentifier:launcher];
    NSImage *icon=[[NSImage alloc] initWithContentsOfURL:[appURL URLByAppendingPathComponent:@"Contents/Resources/icon-chatgpt.png"]] ?: [NSWorkspace.sharedWorkspace iconForFile:appURL.path];
    icon.size=NSMakeSize(25,25);
    NSButton *launch=[NSButton buttonWithImage:icon target:self action:@selector(launch:)];
    launch.bezelStyle=NSBezelStyleRounded;
    [launch setAccessibilityLabel:@"Open Codex"];
    [launch.widthAnchor constraintEqualToConstant:52].active=YES;
    _tray.view=launch;
    if (present && [NSTouchBarItem respondsToSelector:@selector(addSystemTrayItem:)]) {
        [NSTouchBarItem addSystemTrayItem:_tray]; present((__bridge CFStringRef)launcher,true);
    }
    BarStart();
    _bar=[NSTouchBar new]; _bar.delegate=self; _bar.defaultItemIdentifiers=@[@"io.github.solips1sm.codex-touchbar.row"];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(activate:) name:NSWorkspaceDidActivateApplicationNotification object:nil];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(motionChanged:) name:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:nil];
    [self observeState];
    [self activate:nil];
}
- (void)launch:(id)sender {
    _expanded=NO;
    [NSWorkspace.sharedWorkspace openApplicationAtURL:appURL configuration:[NSWorkspaceOpenConfiguration configuration] completionHandler:nil];
    [self activate:nil];
}
- (void)activate:(NSNotification *)note {
    BOOL front=[NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier isEqual:bundle];
    if (!front) {
        if (_panel) [self toggleControls];
        [self closeOptions];
        _expanded=NO;
        if (_requested) { _requested=nil; _selected=_resolvedID; }
    } else [self sync];
    if (front && !_expanded && !_shown && [NSTouchBar respondsToSelector:@selector(presentSystemModalTouchBar:placement:systemTrayItemIdentifier:)]) {
        if (_row && !_editing) [self restoreList];
        [NSTouchBar presentSystemModalTouchBar:_bar placement:1 systemTrayItemIdentifier:launcher];
        _shown=YES;
        [self updateMotion];
    } else if ((!front || _expanded) && _shown) {
        [NSTouchBar dismissSystemModalTouchBar:_bar]; _shown=NO;
        [self updateMotion];
    }
}
- (NSTouchBarItem *)touchBar:(NSTouchBar *)bar makeItemForIdentifier:(NSTouchBarItemIdentifier)identifier {
    NSCustomTouchBarItem *item=[[NSCustomTouchBarItem alloc] initWithIdentifier:identifier];
    NSUserDefaults *prefs=NSUserDefaults.standardUserDefaults;
    _pins=[[prefs arrayForKey:@"BarPins"] mutableCopy] ?: [NSMutableArray array];
    _labels=[[prefs dictionaryForKey:@"BarLabels"] mutableCopy] ?: [NSMutableDictionary dictionary];
    _icons=[[prefs dictionaryForKey:@"BarIcons"] mutableCopy] ?: [NSMutableDictionary dictionary];
    _row=[[NSView alloc] initWithFrame:NSMakeRect(0,0,1004,30)];
    [_row.widthAnchor constraintEqualToConstant:1004].active=YES;
    [_row.heightAnchor constraintEqualToConstant:30].active=YES;
    _row.wantsLayer=YES;
    _home=[[NSView alloc] initWithFrame:NSMakeRect(0,0,40+5*slot,30)];
    _list=[[NSView alloc] initWithFrame:_home.frame];
    [_row addSubview:_home]; [_row addSubview:_list];
    NSArray *names=@[@"Projects",@"Active",@"Recent"], *icons=@[@"folder",@"bolt.fill",@"clock"];
    CGFloat third=NSWidth(_home.frame)/3;
    for (int i=0;i<3;i++) [self button:_home x:round(third*i) width:round(third*(i+1))-round(third*i) title:names[i] image:icons[i] action:names[i] label:names[i]];
    BarKey *dot=[self button:_list x:0 width:40 title:@"" image:@"face.smiling" action:@"dot" label:@"Open Dot panel"];
    _dot=dot;
    dot.image=[NSBundle.mainBundle imageForResource:@"touchbar-dot"] ?: dot.image;
    [dot setAccessibilityHelp:@"Hold for other chat lists"];
    dot.accessibilityCustomActions=@[[[NSAccessibilityCustomAction alloc] initWithName:@"Other chat lists" target:self selector:@selector(listOptions:)]];
    NSPressGestureRecognizer *more=[[NSPressGestureRecognizer alloc] initWithTarget:self action:@selector(dotHeld:)];
    more.allowedTouchTypes=NSTouchTypeMaskDirect;
    more.numberOfTouchesRequired=1;
    more.minimumPressDuration=.45;
    more.allowableMovement=7;
    more.delaysPrimaryMouseButtonEvents=YES;
    [dot addGestureRecognizer:more];
    _strip=[[NSScrubber alloc] initWithFrame:NSMakeRect(40,0,5*slot,30)];
    NSScrubberFlowLayout *layout=[NSScrubberFlowLayout new];
    layout.itemSize=NSMakeSize(slot,30);
    layout.itemSpacing=0;
    _strip.scrubberLayout=layout;
    _strip.itemAlignment=NSScrubberAlignmentLeading;
    _strip.mode=NSScrubberModeFree; _strip.continuous=NO; _strip.showsArrowButtons=NO;
    _strip.showsAdditionalContentIndicators=NO;
    _strip.selectionOverlayStyle=nil; _strip.selectionBackgroundStyle=nil;
    [_strip registerClass:Entry.class forItemIdentifier:@"entry"];
    NSPressGestureRecognizer *hold=[[NSPressGestureRecognizer alloc] initWithTarget:self action:@selector(held:)];
    hold.allowedTouchTypes=NSTouchTypeMaskDirect;
    hold.numberOfTouchesRequired=1;
    hold.minimumPressDuration=.45;
    hold.allowableMovement=7;
    hold.delegate=self;
    [_strip addGestureRecognizer:hold];
    _strip.delegate=self; _strip.dataSource=self;
    _strip.wantsLayer=YES; [_list addSubview:_strip];
    _roots=[[RootFlow alloc] initWithFrame:_strip.frame];
    _roots.strip=_strip;
    _roots.hidden=YES;
    [_roots setAccessibilityElement:NO];
    [_list addSubview:_roots];
    _speak=[self button:_row x:622 width:166 title:@"" image:@"mic.fill" action:@"speak" label:@"Speak in Codex"];
    _queue=[self button:_row x:792 width:166 title:@"" image:@"arrow.up" action:@"queue" label:@"Send or queue message"];
    _queue.image=[_queue.image imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:21 weight:NSFontWeightSemibold]];
    _controls=[self button:_row x:958 width:46 title:@"" image:@"switch.2" action:@"controls" label:@"Control Center"];
    [self restoreList]; [self sync]; item.view=_row;
    return item;
}
- (void)restoreList {
    NSString *page=[NSUserDefaults.standardUserDefaults stringForKey:lastList];
    if (!page.length) {
        _page=nil;
        _home.hidden=NO; _list.hidden=YES;
        return;
    }
    if (_catalog && ![@[@"Projects",@"Active",@"Recent"] containsObject:page] &&
        ![[_catalog[@"projects"] valueForKey:@"id"] containsObject:page]) page=@"Projects";
    [self show:page];
}
- (void)choose:(NSString *)page {
    [NSUserDefaults.standardUserDefaults setObject:page forKey:lastList];
    [self show:page];
}
- (void)dotHeld:(NSPressGestureRecognizer *)press {
    if (press.state==NSGestureRecognizerStateBegan) [self listOptions:press];
    if (press.state==NSGestureRecognizerStateCancelled) [self closeOptions];
}
- (BOOL)listOptions:(id)sender {
    if (_options || _editing || !_page) return NO;
    [self showEmptyMenu];
    [self button:_options x:0 width:40 title:@"" image:@"ellipsis" action:@"dismissLists" label:@"Back to chats"];
    NSArray *names=@[@"Projects",@"Active",@"Recent"], *icons=@[@"folder",@"bolt.fill",@"clock"];
    BOOL project=![names containsObject:_page];
    CGFloat x=40;
    for (NSUInteger i=0;i<names.count;i++) {
        if ([names[i] isEqual:_page] || (project && i==2)) continue;
        [self button:_options x:x width:2.5*slot title:names[i] image:icons[i] action:names[i] label:names[i]];
        x+=2.5*slot;
    }
    return YES;
}
- (void)updateReminder {
    BOOL idle=[_catalog[@"idle"] boolValue] && !_starting && !_queue.pending && ![_state[@"recording"] boolValue];
    if (idle!=(_dot.title.length>0)) {
        _dot.title=idle ? @"WORK!" : @"";
        _dot.accessibilityLabel=idle ? @"Work reminder, open Dot panel" : @"Open Dot panel";
        _dot.needsDisplay=YES;
    }
}

- (void)sync {
    [self updateMotion];
    BOOL recording=[_state[@"recording"] boolValue];
    BOOL wasRecording=_speak.bezelColor!=nil;
    if (recording) { _starting=NO; _speak.missed=NO; }
    if (wasRecording!=recording) {
        _queue.pending=NO;
        settle(_speak);
    }
    _speak.pending=_starting;
    // Start on contact. Finish and all submission actions still require release.
    [_speak sendActionOn:recording ? NSEventMaskLeftMouseUp : NSEventMaskLeftMouseDown];

    [_speak setAccessibilityLabel:recording ? @"Finish into draft" : @"Speak in Codex"];
    _speak.enabled=!_starting && (recording || [_state[@"canDictate"] boolValue]);
    _speak.bezelColor=recording ? NSColor.systemRedColor : nil;
    if (!recording) [(BarKey *)_speak sample:0];
    [_queue setAccessibilityLabel:recording ? @"Transcribe and send" : @"Queue message"];
    _queue.enabled=[_state[@"canQueue"] boolValue] && !_requested && !_starting;
    if (_requested) _speak.enabled=NO;
    if (_speak.pending) [_speak setAccessibilityLabel:@"Starting dictation"];
    if (_speak.missed) [_speak setAccessibilityLabel:@"Recording not detected"];
    if (_queue.pending) { _queue.enabled=NO; _speak.enabled=NO; }
    _speak.needsDisplay=_queue.needsDisplay=YES;
}
- (void)observeState {
    _poll=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,controlIO);
    dispatch_source_set_timer(_poll,DISPATCH_TIME_NOW,150*NSEC_PER_MSEC,10*NSEC_PER_MSEC);
    __block NSDictionary *last;
    __block double refresh=0;
    dispatch_queue_t reader=dispatch_queue_create("catalog",DISPATCH_QUEUE_SERIAL);
    dispatch_semaphore_t available=dispatch_semaphore_create(1);
    dispatch_source_set_event_handler(_poll,^{
        @autoreleasepool {
            BOOL front=[NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier isEqual:bundle];
            NSDictionary *state=front ? (BarState() ?: @{}) : @{};
            if (![state isEqual:last]) {
                last=[state copy];
                dispatch_async(dispatch_get_main_queue(),^{ [self accept:state]; });
                MeterSetActive([state[@"recording"] boolValue], ^(CGFloat sample) {
                    if (self->_shown) [(BarKey *)self->_speak sample:sample];
                });
            }
            if (now()>=refresh && dispatch_semaphore_wait(available,DISPATCH_TIME_NOW)==0) {
                refresh=now()+1;
                dispatch_async(reader,^{
                    @autoreleasepool {
                        NSDictionary *catalog=BarCatalog();
                        dispatch_async(dispatch_get_main_queue(),^{
                            UpdateCapsPulse([catalog[@"since"] count]>0);
                            if (!front) return;
                            UpdateKeyboardPulse([catalog[@"keyboardIdle"] boolValue] && !self->_starting &&
                                !self->_queue.pending && ![self->_state[@"recording"] boolValue] && [self->_state[@"canDictate"] boolValue]);
                            if (![catalog isEqual:self->_catalog] && [catalog[@"chats"] count]) {
                                BOOL initial=!self->_catalog;
                                self->_stale=YES;
                                self->_catalog=catalog;
                                [self accept:self->_state];
                                if (self->_page) [self updateSelection];
                                if (initial && self->_page) [self restoreList];
                            }
                            if (self->_stale && self->_shown && !self->_tracking && !self->_options && !self->_away &&
                                !self->_requested && !self->_editing && !self->_starting && ![self->_state[@"recording"] boolValue] &&
                                self->_page && ![self isProject])
                                [self show:self->_page];
                        });
                    }
                    dispatch_semaphore_signal(available);
                });
            }
        }
    });
    dispatch_resume(_poll);
}
- (void)accept:(NSDictionary *)state {
    if ((_state==state || [_state isEqual:state]) && _resolvedCatalog==_catalog && !_requested && _selected==_resolvedID) return;
    _state=state;
    NSString *title=state[@"title"] ?: @"";
    if (_resolvedCatalog!=_catalog || ![_resolvedTitle isEqual:title]) {
        _resolvedCatalog=_catalog;
        _resolvedTitle=[title copy];
        NSString *identity=nil;
        if (title.length) for (NSDictionary *chat in _catalog[@"chats"]) {
            if ([chat[@"name"] caseInsensitiveCompare:title]==NSOrderedSame) {
                if (identity) {identity=nil; break;}
                identity=chat[@"id"];
            }
        }
        _resolvedID=identity;
    }
    NSString *identity=_resolvedID;
    if (_requested && [_requested isEqual:identity]) {
        NSLog(@"navigation confirmed title_ms=%.1f",(now()-_started)*1000);
        _requested=nil;
        [self updateSelection];
    }
    if (!_requested && ![_selected isEqual:identity] && (_selected || identity)) {
        _selected=identity;
        if (_page) [self updateSelection];
    }
    [self sync];
}
- (BOOL)isProject { return [_page isEqual:@"Projects"]; }
- (NSString *)selection {
    if (![self isProject]) return _selected;
    for (NSDictionary *r in _catalog[@"chats"]) if ([r[@"id"] isEqual:_selected]) return r[@"project"];
    return nil;
}
- (void)configure:(Entry *)entry at:(NSInteger)i {
    if (!entry || i<0 || i>=(NSInteger)_items.count) return;
    NSDictionary *row=_items[i];
    NSString *key=row[@"id"];
    NSString *name=_labels[key] ?: row[@"name"];
    BOOL pinned=![self isProject] && [_pins containsObject:key];
    BOOL current=[key isEqual:[self selection]];
    BOOL pending=[key isEqual:_requested];
    NSString *status=[self isProject] ? nil : _catalog[@"statuses"][key];
    BOOL first=i==0 && priority(status)<3;
    double since=first ? [_catalog[@"since"][key] doubleValue] : 0;
    BOOL linked=first && i+1<(NSInteger)_items.count &&
        priority(_catalog[@"statuses"][_items[i+1][@"id"]])<3;
    if ([name containsString:@"\n"]) name=[name stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    if (entry.attentionSince==since && entry.linked==linked && entry.current==current && entry.pinned==pinned && entry.pending==pending &&
        [entry.text isEqual:name] && (entry.icon==_icons[key] || [entry.icon isEqual:_icons[key]]) &&
        (entry.status==status || [entry.status isEqual:status])) return;
    if (pending!=entry.pending && entry.text && !_updating) settle(entry);
    entry.pending=pending;
    entry.icon=_icons[key];
    entry.pinned=pinned;
    entry.current=current;
    entry.text=name;
    entry.status=status;
    entry.linked=linked;
    entry.attentionSince=since;
    [entry setAccessibilityValue:pending ? @"Opening" : status];
    [entry setAccessibilityLabel:pinned ? [name stringByAppendingString:@", pinned"] : name];
    [entry setAccessibilitySelected:current];
    entry.needsDisplay=YES;
}
- (void)motionChanged:(NSNotification *)note {
    [self updateMotion];
    _dot.needsDisplay=YES;
    for (NSUInteger i=0;i<_items.count;i++) [_strip itemViewForItemAtIndex:i].needsDisplay=YES;
}
- (void)updateMotion {
    [self updateReminder];
    BOOL active=_shown && _page && (_dot.title.length || (![self isProject] && [_catalog[@"since"] count])) &&
                !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    if (!active) { _roots.hidden=YES; [_motion invalidate]; _motion=nil; return; }
    if (_motion) return;
    _motion=[NSTimer scheduledTimerWithTimeInterval:1./30 repeats:YES block:^(NSTimer * __unused timer) {
        if (self->_dot.title.length && !self->_options && !self->_editing)
            self->_dot.needsDisplay=YES;
        BOOL paused=self->_options || self->_editing || self->_tracking || self->_away;
        Entry *first=paused || !self->_strip.numberOfItems ? nil : (Entry *)[self->_strip itemViewForItemAtIndex:0];
        BOOL flowing=first.attentionSince && NSDate.date.timeIntervalSince1970-first.attentionSince>=rootStart;
        if (self->_roots.hidden==flowing) self->_roots.hidden=!flowing;
        if (flowing) self->_roots.needsDisplay=YES;
        if (paused) return;
        NSRange range=self->_visible.length ? self->_visible : NSMakeRange(0,5);
        for (NSUInteger i=range.location;i<MIN(NSMaxRange(range),self->_items.count);i++) {
            Entry *entry=(Entry *)[self->_strip itemViewForItemAtIndex:i];
            if (entry.linked || (entry.attentionSince && NSDate.date.timeIntervalSince1970-entry.attentionSince>=120)) entry.needsDisplay=YES;
        }
    }];
}
- (void)updateSelection {
    NSRange range=_visible.length ? NSIntersectionRange(_visible,NSMakeRange(0,_items.count)) : NSMakeRange(0,_items.count);
    for (NSUInteger i=range.location;i<NSMaxRange(range);i++) {
        Entry *entry=(Entry *)[_strip itemViewForItemAtIndex:i];
        if (entry) [self configure:entry at:i];
    }
}
- (void)show:(NSString *)page {
    double start=now();
    _page=page;
    _stale=_away=NO;
    NSArray *rows=_catalog[@"chats"] ?: @[];
    if ([self isProject]) rows=_catalog[@"projects"] ?: @[];
    else if ([page isEqual:@"Active"] || [page isEqual:@"Recent"]) rows=[rows filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"active == YES"]];
    else if (![page isEqual:@"Recent"]) {
        rows=[rows filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"project == %@",page]];
        for (NSDictionary *p in _catalog[@"projects"]) if ([p[@"id"] isEqual:page] && [p[@"order"] count]) {
            NSArray *order=p[@"order"];
            rows=[rows sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){
                NSUInteger i=[order indexOfObject:a[@"id"]],j=[order indexOfObject:b[@"id"]];
                return i<j ? NSOrderedAscending : (i>j ? NSOrderedDescending : NSOrderedSame);
            }];
            break;
        }
    }
    if (![self isProject] && _pins.count && rows.count) {
        NSMutableDictionary *byID=[NSMutableDictionary dictionary];
        for (NSDictionary *row in rows) byID[row[@"id"]]=row;
        NSMutableArray *ordered=[NSMutableArray array];
        for (NSString *key in _pins) if (byID[key]) {
            [ordered addObject:byID[key]];
            [byID removeObjectForKey:key];
        }
        for (NSDictionary *row in rows) if (byID[row[@"id"]]) [ordered addObject:row];
        rows=ordered;
    }
    if (![self isProject] && rows.count) {
        // Preserve pin order and the selected list's ordering inside each group.
        NSMutableArray *groups[4] = {[NSMutableArray array],[NSMutableArray array],
                                     [NSMutableArray array],[NSMutableArray array]};
        for (NSDictionary *row in rows) [groups[priority(_catalog[@"statuses"][row[@"id"]])] addObject:row];
        for (int i=1;i<4;i++) [groups[0] addObjectsFromArray:groups[i]];
        rows=groups[0];
    }
    if (!rows.count) rows=@[@{@"id":@"", @"name":_catalog ? @"No chats" : @"Loading"}];
    BOOL reload=![_items isEqual:rows] || _strip.numberOfItems!=(NSInteger)rows.count;
    _items=rows;
    [self updateMotion];
    _updating=YES;
    BOOL reveal=_list.hidden;
    _home.hidden=YES; _list.hidden=NO;
    if (reveal) settle(_list);
    _strip.selectedIndex=-1;
    if (reload) {
        _visible=NSMakeRange(0,0);
        [_strip reloadData];
    } else [self updateSelection];
    if (_items.count) {
        BOOL latest=![self isProject];
        NSUInteger idx=latest ? 0 : [[_items valueForKey:@"id"] indexOfObject:[self selection] ?: @""];
        [_strip scrollItemAtIndex:latest || idx==NSNotFound || idx<5 ? 0 : idx-2 toAlignment:NSScrubberAlignmentLeading];
    }
    _updating=NO;
    [_strip layoutSubtreeIfNeeded];
    double layout=now();
    dispatch_async(dispatch_get_main_queue(),^{
        NSLog(@"list %@ items=%lu layout_ms=%.2f next_turn_ms=%.2f",[page isEqual:@"Recent"]?@"recent":@"other",(unsigned long)rows.count,(layout-start)*1000,(now()-start)*1000);
    });
}
- (void)didBeginInteractingWithScrubber:(NSScrubber *)s { _tracking=YES; _roots.hidden=YES; }
- (void)didFinishInteractingWithScrubber:(NSScrubber *)s { _tracking=NO; }
- (void)didCancelInteractingWithScrubber:(NSScrubber *)s { _tracking=NO; }
- (void)scrubber:(NSScrubber *)s didChangeVisibleRange:(NSRange)range { _visible=range; _away=range.location>0; [self updateSelection]; }
- (NSInteger)numberOfItemsForScrubber:(NSScrubber *)scrubber { return _items.count; }
- (NSScrubberItemView *)scrubber:(NSScrubber *)scrubber viewForItemAtIndex:(NSInteger)i {
    Entry *entry=[scrubber makeItemWithIdentifier:@"entry" owner:self];
    entry.wantsLayer=YES;
    [self configure:entry at:i]; return entry;
}
- (void)scrubber:(NSScrubber *)scrubber didSelectItemAtIndex:(NSInteger)i {
    if (_options) { scrubber.selectedIndex=-1; return; }
    if (_updating || i<0 || i>=(NSInteger)_items.count || !_shown) return;
    NSString *key=_items[i][@"id"];
    if (!key.length) return;
    settle([scrubber itemViewForItemAtIndex:i]);
    if ([self isProject]) {
        dispatch_async(dispatch_get_main_queue(),^{ if ([self isProject]) [self choose:key]; });
    } else {
        // NSScrubber suppresses a repeat tap even if Codex changed through its own UI.
        dispatch_async(dispatch_get_main_queue(),^{
            self->_updating=YES;
            self->_strip.selectedIndex=-1;
            self->_updating=NO;
        });
        [self openChat:key];
    }
}
- (void)openChat:(NSString *)key {
    if (![NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier isEqual:bundle] ||
        ![[NSUUID alloc] initWithUUIDString:key] || [key isEqual:_requested] || [_state[@"recording"] boolValue]) return;
    if (_starting || _queue.pending) return;
    if (!_requested && [key isEqual:_selected]) return;
    double start=now();
    _started=start; _requested=key; _previous=_selected; _selected=key;
    [self updateSelection]; [self sync];
    NSURL *url=[NSURL URLWithString:[@"codex://threads/" stringByAppendingString:key]];
    pid_t pid=NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
    dispatch_async(_navigation,^{
        if (NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier!=pid || now()-start>.5) return;
        NSWorkspaceOpenConfiguration *cfg=[NSWorkspaceOpenConfiguration configuration];
        cfg.activates=NO;
        [NSWorkspace.sharedWorkspace openURLs:@[url] withApplicationAtURL:appURL configuration:cfg completionHandler:^(NSRunningApplication *app,NSError *err) {
            NSLog(@"navigation accepted=%d workspace_ms=%.2f",app!=nil,(now()-start)*1000);
            if (err) dispatch_async(dispatch_get_main_queue(),^{
                if (self->_started==start && self->_requested) {
                    self->_requested=nil; self->_selected=self->_previous;
                    [self updateSelection]; [self sync];
                }
            });
        }];
    });
    NSLog(@"navigation dispatch_ms=%.2f",(now()-start)*1000);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,6*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        if (self->_started==start && self->_requested) {
            self->_requested=nil;
            self->_selected=self->_resolvedID;
            [self sync];
            [self updateSelection];
            NSLog(@"navigation title unconfirmed");
        }
    });
}
- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture shouldRecognizeSimultaneouslyWithGestureRecognizer:(NSGestureRecognizer *)other {
    return YES;
}
- (void)held:(NSPressGestureRecognizer *)press {
    if (press.state!=NSGestureRecognizerStateBegan || !_shown || _editing || _options || !_page) return;
    NSPoint p=[press locationInView:_strip];
    for (NSInteger i=0;i<(NSInteger)_items.count;i++) {
        NSView *entry=[_strip itemViewForItemAtIndex:i];
        if (entry && NSPointInRect(p,[entry convertRect:entry.bounds toView:_strip])) {
            [self optionsForRow:_items[i]];
            return;
        }
    }
}
- (void)closeOptions {
    [_options removeFromSuperview];
    _options=nil;
    _targetRow=nil;
}
- (void)showEmptyMenu {
    _options=[[NSView alloc] initWithFrame:_list.bounds];
    _options.wantsLayer=YES;
    _options.layer.backgroundColor=NSColor.blackColor.CGColor;
    [_list addSubview:_options];
    settle(_options);
}
- (void)optionsForRow:(NSDictionary *)row {
    NSString *key=row[@"id"];
    if (!key.length) return;
    [self closeOptions];
    _targetRow=row;
    BOOL project=[self isProject], pinned=[_pins containsObject:key];
    NSString *name=_labels[key] ?: row[@"name"];
    _options=project ? _projectMenu : _chatMenu;
    if (_options && NSEqualSizes(_options.frame.size,_list.bounds.size)) {
        for (NSButton *button in _options.subviews) {
            if ([button.identifier isEqual:@"back"] && ![button.title isEqual:name]) button.title=name;
            if ([button.identifier isEqual:@"pin"] && ![button.title isEqual:(pinned ? @"Unpin" : @"Pin")]) {
                button.title=pinned ? @"Unpin" : @"Pin";
                button.image=symbol(pinned ? @"pin.slash" : @"pin");
                [button setAccessibilityLabel:button.title];
            }
        }
        [_list addSubview:_options];
        settle(_options);
        return;
    }
    [self showEmptyMenu];
    if (project) _projectMenu=_options;
    else _chatMenu=_options;
    NSArray *actions=[self isProject] ? @[@"back",@"icon",@"label",@"reset"] : @[@"back",@"pin",@"icon",@"label",@"reset"];
    NSArray *titles=@[name,pinned?@"Unpin":@"Pin",@"Icon",@"Short name",@"Reset"];
    NSArray *symbols=@[@"chevron.left",pinned?@"pin.slash":@"pin",@"square.grid.2x2",@"pencil",@"arrow.counterclockwise"];
    CGFloat w=NSWidth(_options.bounds)/actions.count;
    for (NSUInteger i=0;i<actions.count;i++) {
        NSUInteger j=i && [self isProject] ? i+1 : i;
        NSButton *b=[self button:_options x:i*w width:w title:titles[j] image:symbols[j] action:actions[i] label:i?titles[j]:@"Back"];
        b.action=@selector(customize:);
    }
}
- (void)customize:(NSButton *)b {
    NSString *key=_targetRow[@"id"], *a=b.identifier;
    if (!key.length || b.superview!=_options) return;
    if ([a isEqual:@"back"]) { [self closeOptions]; return; }
    if ([a isEqual:@"options"]) { [self optionsForRow:_targetRow]; return; }
    if ([a isEqual:@"icon"]) {
        [_options removeFromSuperview];
        [self showEmptyMenu];
        NSArray *icons=@[@"options",@"star.fill",@"bolt.fill",@"hammer.fill",@"globe",@"eye",@"terminal",@"leaf.fill",@"heart.fill",@"clear"];
        NSArray *names=@[@"Back",@"Star",@"Bolt",@"Hammer",@"Globe",@"Eye",@"Terminal",@"Leaf",@"Heart",@"Remove icon"];
        CGFloat w=NSWidth(_options.bounds)/icons.count;
        for (NSUInteger i=0;i<icons.count;i++) {
            NSString *image=i==0 ? @"chevron.left" : i==icons.count-1 ? @"xmark.circle" : icons[i];
            NSButton *item=[self button:_options x:i*w width:w title:@"" image:image action:icons[i] label:names[i]];
            item.action=@selector(customize:);
            if ([_icons[key] isEqual:icons[i]]) item.bezelColor=NSColor.controlAccentColor;
        }
        return;
    }
    BOOL reorder=[a isEqual:@"pin"];
    if (reorder) {
        if ([_pins containsObject:key]) [_pins removeObject:key];
        else [_pins addObject:key];
    } else if ([a isEqual:@"label"]) {
        NSString *name=_targetRow[@"name"];
        [self closeOptions];
        _editing=YES;
        NSAlert *alert=[NSAlert new];
        alert.messageText=@"Touch Bar short name";
        alert.informativeText=@"Leave blank to use the original name in Codex.";
        NSTextField *field=[[NSTextField alloc] initWithFrame:NSMakeRect(0,0,300,24)];
        field.placeholderString=name;
        field.stringValue=_labels[key] ?: @"";
        alert.accessoryView=field;
        [alert addButtonWithTitle:@"Save"];
        [alert addButtonWithTitle:@"Cancel"];
        alert.window.initialFirstResponder=field;
        NSRunningApplication *previous=NSWorkspace.sharedWorkspace.frontmostApplication;
        [NSApp activateIgnoringOtherApps:YES];
        NSModalResponse response=[alert runModal];
        _editing=NO;
        if (NSApp.active && [previous.bundleIdentifier isEqual:bundle]) [previous activateWithOptions:0];
        if (response!=NSAlertFirstButtonReturn) return;
        NSString *text=[field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        _labels[key]=text.length ? text : nil;
    } else if ([a isEqual:@"reset"]) {
        [_labels removeObjectForKey:key];
        [_icons removeObjectForKey:key];
    } else _icons[key]=[a isEqual:@"clear"] ? nil : a;
    NSUserDefaults *prefs=NSUserDefaults.standardUserDefaults;
    [prefs setObject:_pins forKey:@"BarPins"];
    [prefs setObject:_labels forKey:@"BarLabels"];
    [prefs setObject:_icons forKey:@"BarIcons"];
    [self closeOptions];
    if (reorder) [self show:_page];
    else [self updateSelection];
}
- (void)toggleControls {
    BOOL open=!_panel;
    if (open) {
        _panel=[[NSView alloc] initWithFrame:NSMakeRect(0,0,NSMinX(_controls.frame),30)];
        _panel.wantsLayer=YES;
        _panel.layer.backgroundColor=NSColor.blackColor.CGColor;
        BarKey *mute=[self button:_panel x:896 width:62 title:@"" image:@"speaker.slash.fill" action:@"mute" label:@"Mute"];
        [self button:_panel x:0 width:46 title:@"" image:@"chevron.left" action:@"expand" label:@"Show macOS Control Strip"];
        BarSystemControls(_panel,mute);
        [_row addSubview:_panel];
        settle(_panel);
    } else {
        [_panel removeFromSuperview];
        _panel=nil;
    }
    _editing=open;
    _home.hidden=open || _page!=nil;
    _list.hidden=open || !_page;
    _speak.hidden=_queue.hidden=open;
    _controls.image=symbol(open ? @"xmark" : @"switch.2");
    _controls.accessibilityLabel=open ? @"Close Control Center" : @"Control Center";
    _controls.needsDisplay=YES;
}
- (void)tap:(NSButton *)b {
    NSString *a=b.identifier;
    if ([a isEqual:@"dot"]) {
        if (_options || !_shown || _editing) return;
        NSWorkspaceOpenConfiguration *cfg=[NSWorkspaceOpenConfiguration configuration];
        cfg.activates=NO;
        [NSWorkspace.sharedWorkspace openURLs:@[[NSURL URLWithString:@"codex://dots"]]
                        withApplicationAtURL:appURL configuration:cfg
                        completionHandler:^(NSRunningApplication *app,NSError *error) {
            NSLog(@"Dot panel accepted=%d error=%ld",app!=nil,(long)error.code);
        }];
        return;
    }
    [self closeOptions];
    if ([a isEqual:@"dismissLists"]) return;
    else if ([a isEqual:@"controls"]) [self toggleControls];
    else if ([a isEqual:@"expand"]) {
        if (_panel) [self toggleControls];
        _expanded=YES; [self activate:nil];
    } else if ([a isEqual:@"speak"] || [a isEqual:@"queue"]) {
        if (!b.enabled || _requested || _starting || _queue.pending || now()-_lastPress<.2) return;
        _lastPress=now();
        NSEvent *event=NSApp.currentEvent;
        double age=event ? (NSProcessInfo.processInfo.systemUptime-event.timestamp)*1000 : -1;
        NSLog(@"Touch Bar %@ recording=%d event=%ld age_ms=%.2f",a,[_state[@"recording"] boolValue],(long)event.type,age);
        BOOL recording=[_state[@"recording"] boolValue];
        if ([a isEqual:@"speak"] && !recording) {
            _speak.missed=NO; _starting=YES;
            [self sync];
            double stamp=_lastPress;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_main_queue(),^{
                if (self->_lastPress!=stamp || !self->_starting) return;
                self->_starting=NO; self->_speak.missed=YES;
                [self sync];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC),dispatch_get_main_queue(),^{
                    if (self->_speak.missed) { self->_speak.missed=NO; [self sync]; }
                });
            });
        } else if (b==_queue) {
            _queue.pending=YES;
            [self sync];
            double stamp=_lastPress;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,1200*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
                if (self->_lastPress==stamp && self->_queue.pending) {
                    self->_queue.pending=NO;
                    [self sync];
                }
            });
        }
        command([a isEqual:@"speak"] ? (recording?@"finish":@"dictate") : (recording?@"recordSend":@"queue"));
    } else [self choose:a];
}
@end
int main(void) {
    @autoreleasepool {
        NSApplication *app=NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        __attribute__((objc_precise_lifetime)) VoiceBar *delegate=[VoiceBar new];
        app.delegate=delegate;
        [app run];
    }
    return 0;
}
