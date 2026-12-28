#import "SessionHealth.h"
#ifdef __APPLE__
#import <TargetConditionals.h>
#import <mach/mach.h>
#endif
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#endif

NSUInteger BPPSessionHealthSampleFootprint(void) {
#ifdef __APPLE__
    task_vm_info_data_t info = {0};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) == KERN_SUCCESS &&
        count >= TASK_VM_INFO_REV1_COUNT) return info.phys_footprint / (1024 * 1024);
#endif
    return 0;
}

static NSString *const cleanKey = @"BPPSessionHealthClean";
static NSString *const backgroundKey = @"BPPSessionHealthInBackground";
static NSString *const warningsKey = @"BPPSessionHealthMemWarnings";
static NSString *const resetsKey = @"BPPSessionHealthWebResets";
static NSString *const peakKey = @"BPPSessionHealthPeakMB";

@implementation BPPSessionHealth
- (instancetype)initWithDefaults:(NSUserDefaults *)defaults {
    if ((self = [super init])) {
        _defaults = defaults;
        // A fresh install has no evidence of an interrupted session.
        BOOL clean = ![defaults objectForKey:cleanKey] || [defaults boolForKey:cleanKey];
        _previous = [@{@"prevSessionClean":@(clean),
                       @"prevInBackground":@([defaults boolForKey:backgroundKey]),
                       @"prevMemWarnings":@([defaults integerForKey:warningsKey]),
                       @"prevWebResets":@([defaults integerForKey:resetsKey]),
                       @"prevPeakMB":@([defaults integerForKey:peakKey])} copy];
        [self setClean:NO];
    }
    return self;
}

- (void)persist {
    NSUInteger current = BPPSessionHealthSampleFootprint();
    _peak = MAX(_peak, current);
    [_defaults setBool:_clean forKey:cleanKey];
    [_defaults setBool:_inBackground forKey:backgroundKey];
    [_defaults setInteger:_warnings forKey:warningsKey];
    [_defaults setInteger:_resets forKey:resetsKey];
    [_defaults setInteger:_peak forKey:peakKey];
}

- (void)setClean:(BOOL)clean {
    @synchronized (self) {
        _clean = clean;
        [self persist];
    }
}
- (void)setInBackground:(BOOL)inBackground {
    @synchronized (self) {
        _inBackground = inBackground;
        [self persist];
    }
}
- (void)recordMemoryWarning {
    @synchronized (self) {
        ++_warnings;
        [self persist];
    }
}
- (void)recordWebProcessReset {
    @synchronized (self) {
        ++_resets;
        [self persist];
    }
}
- (NSDictionary *)diagnosticFields {
    @synchronized (self) {
        NSMutableDictionary *fields = [NSMutableDictionary dictionaryWithDictionary:_previous];
        [fields addEntriesFromDictionary:@{@"memWarnings":@(_warnings), @"webResets":@(_resets),
                                           @"footprintMB":@(BPPSessionHealthSampleFootprint())}];
        return fields;
    }
}
#if TARGET_OS_IPHONE
- (void)lifecycle:(NSNotification *)note {
    if ([note.name isEqual:UIApplicationWillTerminateNotification]) [self setClean:YES];
    else if ([note.name isEqual:UIApplicationDidEnterBackgroundNotification]) [self setInBackground:YES];
    else if ([note.name isEqual:UIApplicationWillEnterForegroundNotification]) [self setInBackground:NO];
}
#endif
@end

static BPPSessionHealth *session;

void BPPSessionHealthStart(void) {
    @synchronized (BPPSessionHealth.class) {
        if (session) return;
        session = [[BPPSessionHealth alloc] initWithDefaults:NSUserDefaults.standardUserDefaults];
#if TARGET_OS_IPHONE
        for (NSString *name in @[UIApplicationDidEnterBackgroundNotification,
                                 UIApplicationWillEnterForegroundNotification,
                                 UIApplicationWillTerminateNotification])
            [NSNotificationCenter.defaultCenter addObserver:session selector:@selector(lifecycle:) name:name object:nil];
#endif
    }
}

void BPPSessionHealthRecordMemoryWarning(void) { [session recordMemoryWarning]; }
void BPPSessionHealthRecordWebProcessReset(void) { [session recordWebProcessReset]; }
NSDictionary *BPPSessionHealthDiagnosticFields(void) { return [session diagnosticFields] ?: @{}; }
