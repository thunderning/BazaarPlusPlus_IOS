#import "GameEncounters.h"
#import "CatalogServer.h"
#import <UIKit/UIKit.h>
#import "UnityRuntime.h"
#include <dlfcn.h>

#define ENCOUNTER_API(X) \
    X(class_is_inited, bool, (const ClassInfo *)) \
    X(class_get_name, const char *, (ClassInfo *)) \
    X(class_get_parent, ClassInfo *, (ClassInfo *)) \
    X(class_is_valuetype, bool, (ClassInfo *)) \
    X(field_get_flags, int, (FieldInfo *)) \
    X(field_get_type, const Type *, (FieldInfo *)) \
    X(field_static_get_value, void, (FieldInfo *, void *)) \
    X(method_get_flags, uint32_t, (const MethodInfo *, uint32_t *)) \
    X(object_get_virtual_method, const MethodInfo *, (Object *, const MethodInfo *)) \
    X(string_length, int32_t, (Object *)) \
    X(string_chars, const uint16_t *, (Object *))

#define MEMBER(name, result, args) result (*name) args;
static struct { ENCOUNTER_API(MEMBER) } game;
#undef MEMBER

static BOOL BindEncounterAPI(void) {
    if (!BindUnity()) return NO;
#define BIND(name, result, args) \
    if (!game.name) game.name = (__typeof__(game.name))dlsym(RTLD_DEFAULT, "il2cpp_" #name); \
    if (!game.name) return NO;
    ENCOUNTER_API(BIND)
#undef BIND
    return YES;
}

static Object *StaticProperty(ClassInfo *klass, const char *name) {
    if (!klass || (!game.class_is_inited(klass) && Method(klass, ".cctor", 0))) return NULL;
    NSString *backing = [NSString stringWithFormat:@"<%s>k__BackingField", name];
    FieldInfo *field = unity.class_get_field_from_name(klass, backing.UTF8String);
    if (field && (game.field_get_flags(field) & 0x10)) {
        const Type *fieldType = game.field_get_type(field);
        ClassInfo *type = fieldType ? unity.class_from_type(fieldType) : NULL;
        if (!type || game.class_is_valuetype(type)) return NULL;
        Object *result = NULL;
        game.field_static_get_value(field, &result);
        return result;
    }
    const MethodInfo *getter = Method(klass, [NSString stringWithFormat:@"get_%s", name].UTF8String, 0);
    return getter && (game.method_get_flags(getter, NULL) & 0x10) ? Call(getter, NULL, NULL, NULL) : NULL;
}

static BOOL IsClass(Object *object, const char *name) {
    return object && unity.object_get_class(object) == FindClass("System", name);
}

static NSString *ManagedString(Object *object) {
    if (!IsClass(object, "String")) return nil;
    int32_t length = game.string_length(object);
    const uint16_t *characters = game.string_chars(object);
    return characters && length >= 0 && length <= 16384
        ? [[NSString alloc] initWithCharacters:characters length:(NSUInteger)length] : nil;
}

static NSString *TemplateID(Object *object) {
    NSUUID *uuid = nil;
    if (IsClass(object, "Guid")) {
        const uint8_t *bytes = unity.object_unbox(object);
        if (!bytes) return nil;
        uint8_t network[16] = {bytes[3], bytes[2], bytes[1], bytes[0], bytes[5], bytes[4], bytes[7], bytes[6]};
        memcpy(network + 8, bytes + 8, 8);
        uuid = [[NSUUID alloc] initWithUUIDBytes:network];
    } else {
        NSString *text = ManagedString(object);
        if (text) uuid = [[NSUUID alloc] initWithUUIDString:text];
    }
    NSString *idText = uuid.UUIDString.lowercaseString;
    return [idText isEqual:@"00000000-0000-0000-0000-000000000000"] ? nil : idText;
}

static NSNumber *BoxedInteger(Object *object) {
    if (!IsClass(object, "Int32") && !IsClass(object, "UInt32")) return nil;
    return @(*(const uint32_t *)unity.object_unbox(object));
}

static NSString *EnumName(Object *value) {
    if (!value || game.class_get_parent(unity.object_get_class(value)) != FindClass("System", "Enum"))
        return nil;
    const MethodInfo *toString = Method(FindClass("System", "Object"), "ToString", 0);
    return toString ? ManagedString(Call(game.object_get_virtual_method(value, toString), value, NULL, NULL)) : nil;
}

static NSString *EncounterRole(void) {
    if (!BindEncounterAPI()) return nil;
    ClassInfo *app = FindClass("TheBazaar", "AppState") ?: FindClass("", "AppState");
    Object *current = StaticProperty(app, "CurrentState");
    for (ClassInfo *type = current ? unity.object_get_class(current) : NULL; type; type = game.class_get_parent(type)) {
        const char *name = game.class_get_name(type);
        if (!name) continue;
        if (!strcmp(name, "ChoiceState")) return @"choice";
        if (!strcmp(name, "EncounterState") || !strcmp(name, "PedestalState")) return @"current";
        if (!strcmp(name, "LevelUpState") || !strcmp(name, "ReplayState") ||
            !strcmp(name, "PVPCombatState") || !strcmp(name, "PVECombatState"))
            break;
    }
    return nil;
}

static Object *PassiveEffect(Object *controller) {
    if (!controller) return NULL;
    ClassInfo *controllerType = FindClass("TheBazaar.UI.Tooltips", "CardTooltipController");
    FieldInfo *passive = controllerType ? unity.class_get_field_from_name(controllerType, "passiveEffectText") : NULL;
    return passive ? unity.field_get_value_object(passive, controller) : NULL;
}

static Object *PassiveText(Object *effect) {
    if (!effect) return NULL;
    FieldInfo *text = unity.class_get_field_from_name(unity.object_get_class(effect), "textObject");
    return text ? unity.field_get_value_object(text, effect) : NULL;
}

static BOOL WriteText(Object *controller, NSString *text) {
    Object *effect = PassiveEffect(controller);
    if (!effect) return NO;
    ClassInfo *type = unity.object_get_class(effect);
    void *args[] = {unity.string_new(text.UTF8String)};
    BOOL success = NO;
    if (args[0]) Call(Method(type, "SetText", 1), effect, args, &success);
    if (!success) return NO;
    Call(Method(type, "ForceRebuildLayout", 0), effect, NULL, NULL);
    Object *rect = Get(controller, "get_PositioningRectTransform") ?: Get(controller, "get_TooltipRectTransform");
    if (rect) {
        void *rectArgs[] = {rect};
        Call(Method(FindClass("UnityEngine", "Canvas"), "ForceUpdateCanvases", 0), NULL, NULL, NULL);
        Call(Method(FindClass("TheBazaar.Utilities", "TempoUIUtility"), "ForceRebuildRecursive", 1), NULL, rectArgs, NULL);
        Call(Method(unity.object_get_class(controller), "KeepTooltipWithinBounds", 0), controller, NULL, NULL);
    }
    return success;
}

@interface EncounterTooltip : NSObject <WKNavigationDelegate>
@property(nonatomic) CatalogServer *server;
@property(nonatomic) WKWebView *worker;
@property(nonatomic) BOOL loaded;
@property(nonatomic) BOOL pending;
@property(nonatomic) NSTimeInterval retryAt;
@property(nonatomic) NSTimeInterval resolvedAt;
@property(nonatomic) NSDictionary *query;
@property(nonatomic) NSString *preview;
@property(nonatomic) GCHandle controller;
@property(nonatomic) NSString *original;
@property(nonatomic) NSString *rendered;
@property(nonatomic) NSString *composed;
@property(nonatomic) NSMutableArray<NSDictionary *> *samples;
@property(nonatomic) NSString *status;
@end

@implementation EncounterTooltip

- (void)record:(NSString *)action query:(NSDictionary *)query preview:(NSString *)preview {
    if (!self.samples) self.samples = [NSMutableArray array];
    if (self.samples.count >= 32) [self.samples removeObjectAtIndex:0];
    [self.samples addObject:@{@"action": action, @"query": query ?: @{}, @"preview": preview ?: @"",
        @"unixTime": @(NSDate.date.timeIntervalSince1970)}];
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    NSData *record = [NSJSONSerialization dataWithJSONObject:@{@"build": @BPP_BUILD_MARKER, @"samples": self.samples}
        options:NSJSONWritingPrettyPrinted error:nil];
    [record writeToURL:[caches URLByAppendingPathComponent:@"BPPEncounterTooltips.json"] atomically:YES];
}

- (void)observe:(NSString *)status {
    if ([self.status isEqual:status]) return;
    self.status = status;
    [self record:status query:nil preview:nil];
}

- (void)startWorker {
    NSString *directory = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"BPPCatalog"];
    self.server = [[CatalogServer alloc] initWithDirectory:directory];
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    [config setURLSchemeHandler:self.server forURLScheme:self.server.pageURL.scheme];
    self.worker = [[WKWebView alloc] initWithFrame:CGRectZero configuration:config];
    self.worker.navigationDelegate = self;
    NSURL *url = [NSURL URLWithString:@"encounter-core.html" relativeToURL:self.server.pageURL].absoluteURL;
    [self.worker loadRequest:[NSURLRequest requestWithURL:url]];
}

- (void)webView:(WKWebView *)view didFinishNavigation:(WKNavigation *)navigation {
    if (view == self.worker) self.loaded = YES;
}

- (void)resetWorker:(WKWebView *)view {
    if (view != self.worker) return;
    self.worker = nil;
    self.server = nil;
    self.loaded = NO;
    self.pending = NO;
    self.retryAt = NSProcessInfo.processInfo.systemUptime + 2;
}

- (void)webView:(WKWebView *)view didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [self record:@"worker-load-error" query:nil preview:error.localizedDescription];
    [self resetWorker:view];
}

- (void)webView:(WKWebView *)view didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [self record:@"worker-load-error" query:nil preview:error.localizedDescription];
    [self resetWorker:view];
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)view {
    [self resetWorker:view];
}

- (void)request:(NSDictionary *)query at:(NSTimeInterval)now {
    if (self.pending || now < self.retryAt) return;
    if (!self.worker) [self startWorker];
    if (!self.loaded) return;
    self.pending = YES;
    WKWebView *worker = self.worker;
    [worker callAsyncJavaScript:@"return await globalThis.describeEncounterTooltip(query);"
        arguments:@{@"query": query} inFrame:nil inContentWorld:WKContentWorld.pageWorld
        completionHandler:^(id result, NSError *error) {
            if (worker != self.worker) return;
            self.pending = NO;
            NSTimeInterval finished = NSProcessInfo.processInfo.systemUptime;
            if (error || ![result isKindOfClass:NSString.class]) {
                self.retryAt = finished + 2;
                if ([self.query isEqual:query]) self.query = nil;
                if (error) [self resetWorker:worker];
                [self record:error ? @"core-error" : @"data-unavailable" query:query preview:error.localizedDescription];
                return;
            }
            self.query = query;
            self.preview = result;
            self.resolvedAt = finished;
        }];
}

- (void)clear {
    if (!self.controller) return;
    Object *controller = unity.gchandle_get_target(self.controller);
    Object *label = PassiveText(PassiveEffect(controller));
    if ([ManagedString(Get(label, "get_text")) isEqual:self.rendered]) WriteText(controller, self.original);
    unity.gchandle_free(self.controller);
    self.controller = 0;
    self.original = nil;
    self.rendered = nil;
    self.composed = nil;
    [self record:@"clear" query:nil preview:nil];
}

- (void)update {
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    if (!BindEncounterAPI()) {
        [self observe:@"unity-unavailable"];
        return;
    }
    NSString *role = EncounterRole();
    if (!role) {
        [self clear];
        [self observe:@"outside-encounter"];
        return;
    }
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (!self.worker && now >= self.retryAt) [self startWorker];

    ClassInfo *data = FindClass("TheBazaar", "Data");
    Object *parent = StaticProperty(data, "TooltipParentComponent");
    Object *controller = NULL;
    Object *label = NULL;
    NSString *idString = nil;
    NSString *text = nil;
    BOOL hasCard = NO;
    BOOL hasEvent = NO;
    ClassInfo *behaviour = FindClass("UnityEngine", "Behaviour");
    ClassInfo *tmpText = FindClass("TMPro", "TMP_Text");
    const char *getters[] = {"get_CardTooltipController", "get_SecondaryCardTooltipController", "get_AuxiliaryTooltipController"};
    for (size_t index = 0; parent && index < sizeof(getters) / sizeof(*getters); index++) {
        Object *candidate = Get(parent, getters[index]);
        Object *card = Get(candidate, "get_CurrentCard") ?: Get(Get(candidate, "get_CurrentTooltipData"), "get_CardInstance");
        if (!card) continue;
        hasCard = YES;
        ClassInfo *cardType = unity.object_get_class(card);
        const char *className = game.class_get_name(cardType) ?: "";
        if (strcmp(className, "EventEncounterCard") && strcmp(className, "EncounterStepCard")) {
            NSString *kind = EnumName(Get(card, "get_Type"));
            if (![kind isEqual:@"EventEncounter"] && ![kind isEqual:@"EncounterStep"]) continue;
        }
        hasEvent = YES;
        Object *textLabel = PassiveText(PassiveEffect(candidate));
        if (!textLabel || !tmpText || !unity.class_is_assignable_from(tmpText, unity.object_get_class(textLabel))) continue;
        Object *active = Call(Method(behaviour, "get_isActiveAndEnabled", 0), textLabel, NULL, NULL);
        if (!active || !*(const bool *)unity.object_unbox(active)) continue;
        NSString *visible = ManagedString(Call(Method(tmpText, "get_text", 0), textLabel, NULL, NULL));
        NSString *templateID = TemplateID(Get(card, "get_TemplateId"));
        if (!visible.length || !templateID) continue;
        controller = candidate;
        label = textLabel;
        text = visible;
        idString = templateID;
        break;
    }
    if (!label) {
        [self clear];
        [self observe:!parent ? @"tooltip-parent-unavailable" : !hasCard ? @"no-active-card" : !hasEvent ? @"other-card" : @"event-text-unavailable"];
        return;
    }
    [self observe:@"event-tooltip-found"];
    BOOL hasPreview = self.controller && unity.gchandle_get_target(self.controller) == controller && [text isEqual:self.rendered];
    NSString *nativeText = hasPreview ? self.original : text;

    Object *run = StaticProperty(data, "Run");
    NSNumber *day = BoxedInteger(Get(run, "get_Day"));
    NSDictionary *query = @{@"id": idString, @"nativeText": nativeText,
        @"day": day.intValue > 0 ? day : NSNull.null,
        @"hero": EnumName(Get(Get(run, "get_Player"), "get_Hero")) ?: NSNull.null,
        @"mode": TemplateID(Get(run, "get_GameModeId")) ?: NSNull.null};

    BOOL resolved = [self.query isEqual:query];
    if (!resolved || now - self.resolvedAt >= 5) [self request:query at:now];
    NSString *preview = [[self.preview stringByReplacingOccurrencesOfString:@"<line-height=1.4em>" withString:@"<line-height=1.2em>"]
        stringByReplacingOccurrencesOfString:@"<line-height=1.9em>" withString:@"<line-height=1.35em>"];
    NSString *combined = resolved && preview.length && preview.length <= 8192 ?
        [NSString stringWithFormat:@"%@\n<size=85%%>%@</size>", nativeText, preview] : nil;
    if (hasPreview && [combined isEqual:self.composed]) return;
    [self clear];
    if (!combined || !WriteText(controller, combined)) return;

    self.controller = unity.gchandle_new(controller, false);
    self.original = nativeText;
    self.composed = combined;
    self.rendered = ManagedString(Get(label, "get_text")) ?: combined;
    [self record:@"append" query:query preview:self.preview];
}
@end

void InstallEncounterTooltips(void) {
    EncounterTooltip *tooltip = [EncounterTooltip new];
    [NSTimer scheduledTimerWithTimeInterval:.18 repeats:YES block:^(NSTimer *timer) { [tooltip update]; }];
}
