#import "TooltipDock.h"
#import "GameEncounters.h"
#include <dlfcn.h>
#include <mach/mach.h>
#include <math.h>
#include <pthread.h>
#include <stddef.h>

typedef struct { float x, y, z; } Vec3;
typedef struct { float x, y, width, height; } DockRect;
typedef struct { double min, max, y; } Bounds;
typedef struct {
    GCHandle controller, data, node, layout, gate, scroll;
    uintptr_t cardIdentity;
    double opening, screenWidth, inset;
    Vec3 home, rest, applied;
    Bounds restingBounds;
    BPPDockReveal reveal;
    float showX, distance, lastScrollX, nativeSlide, slide;
    bool left, recheckRight, sameSide, wroteScroll, concealed;
    BPPTooltipFade fade;
    bool moved, failed, hadTooltip;
} Dock;

static Dock docks[2];
static BPPTooltipTap tap;
static BPPTooltipDockPace pace;
static GCHandle content;
static BPPMonsterBoardShift shift;
static double lastLeft, width, safeLeft, safeRight;
static bool installed, intercepted;
static NSString *const preference = @"BPPTooltipPosition";

BPPTooltipPositionPreset BPPTooltipPreset(void) {
    NSInteger p = [NSUserDefaults.standardUserDefaults integerForKey:preference];
    return p >= 0 && p <= BPPTooltipLeft ? (BPPTooltipPositionPreset)p : BPPTooltipAuto;
}

void BPPSetTooltipPreset(BPPTooltipPositionPreset p) {
    if (p < BPPTooltipAuto || p > BPPTooltipLeft) return;
    [NSUserDefaults.standardUserDefaults setInteger:p forKey:preference];
    BPPTooltipArm(&pace);
}

BPPTooltipPositionPreset BPPCycleTooltipPreset(void) {
    BPPTooltipPositionPreset p = BPPTooltipNextPreset(BPPTooltipPreset());
    BPPSetTooltipPreset(p);
    return p;
}

static Object *Target(GCHandle h) {
    return h ? unity.gchandle_get_target(h) : NULL;
}

static void Hold(GCHandle *h, Object *object) {
    if (*h) unity.gchandle_free(*h);
    *h = object ? unity.gchandle_new(object, false) : 0;
}

static Object *Transform(Object *obj) {
    return Get(obj, "get_transform");
}

static Object *Parent(Object *node) {
    return Get(node, "get_parent");
}

static Object *Member(Object *object, const char *name, const char *getter) {
    return UnityFieldObject(object, name) ?: Get(object, getter);
}

static bool Unpack(Object *box, const char *name, void *out, size_t size) {
    if (!UnityIsKind(box, FindClass("UnityEngine", name))) return false;
    memcpy(out, unity.object_unbox(box), size);
    return true;
}

static bool Vector(Object *box, Vec3 *v) {
    return Unpack(box, "Vector3", v, sizeof(*v)) && isfinite(v->x) && isfinite(v->y) && isfinite(v->z);
}

static bool Local(Object *node, Vec3 *v) {
    return Vector(Get(node, "get_localPosition"), v);
}

static void Place(Object *node, Vec3 v) {
    if (isfinite(v.x) && isfinite(v.y) && isfinite(v.z)) UnitySetProperty(node, "set_localPosition", &v);
}

static Object *Component(Object *node, ClassInfo *type, const char *operation) {
    Object *go = Get(node, "get_gameObject");
    if (!go || !type) return NULL;
    const MethodInfo *m = Overload(unity.object_get_class(go), operation, 1, 0, FindClass("System", "Type"));
    void *args[] = {unity.type_get_object(unity.class_get_type(type))};
    return Call(m, go, args, NULL);
}

static Object *Ensure(Object *node, ClassInfo *type) {
    return Component(node, type, "GetComponent") ?: Component(node, type, "AddComponent");
}

static Object *Camera(Object *node) {
    ClassInfo *canvas = FindClass("UnityEngine", "Canvas");
    for (int i = 0; node && i < 32; i++, node = Parent(node)) {
        Object *own = Component(node, canvas, "GetComponent");
        if (!own) continue;
        Object *root = Get(own, "get_rootCanvas") ?: own;
        int32_t mode = 0;
        UnityReadInt32(Get(root, "get_renderMode"), &mode);
        return mode ? Get(root, "get_worldCamera") : NULL;
    }
    return NULL;
}

static bool Project(Object *camera, Vec3 *point) {
    if (!camera) return true;
    void *args[] = {point};
    return Vector(Call(Method(unity.object_get_class(camera), "WorldToScreenPoint", 1),
                       camera, args, NULL), point) && point->z > 0;
}

// Transform the four local corners, including rotation and perspective.
static bool Measure(Object *node, Object *camera, Bounds *bounds) {
    DockRect rect;
    if (!Unpack(Get(node, "get_rect"), "Rect", &rect, sizeof(rect))) return false;
    const MethodInfo *method = Method(unity.object_get_class(node), "TransformPoint", 1);
    double min = INFINITY, max = -INFINITY, low = INFINITY, high = -INFINITY;
    for (int i = 0; i < 4; i++) {
        Vec3 p = {rect.x + ((i & 1) ? rect.width : 0), rect.y + ((i & 2) ? rect.height : 0), 0};
        void *args[] = {&p};
        if (!Vector(Call(method, node, args, NULL), &p) || !Project(camera, &p)) return false;
        min = fmin(min, p.x);
        max = fmax(max, p.x);
        low = fmin(low, p.y);
        high = fmax(high, p.y);
    }
    *bounds = (Bounds){min, max, (low + high)/2};
    return max > min;
}

static double Center(Bounds b) {
    return (b.min + b.max)/2;
}

static bool Descendant(Object *node, Object *root) {
    if (!node || !root) return false;
    void *args[] = {root};
    return node == root || UnityUnboxBool(Call(Method(unity.object_get_class(node), "IsChildOf", 1), node, args, NULL));
}

static Object *Column(Object *controller, Object *host, Object *camera, Object **scrollRoot) {
    Object *start = Member(controller, "rectTransform", "get_rectTransform") ?: Get(controller, "get_TooltipRectTransform");
    Object *preferred[] = {Get(controller, "get_MobileSecondaryTooltipContainer"),
        Get(controller, "get_CanvasContentRectTransform"), Get(controller, "get_ContentForWorldBounds")};
    Object *scroll = Get(controller, "get_MobileSecondaryTooltipScrollRect");
    Object *inside = Get(scroll, "get_content");
    ClassInfo *scrollType = FindClass("UnityEngine.UI", "ScrollRect");
    if (!scrollType || !host) return NULL;
    // Only ancestors of the controller may move. Discard every candidate below each scroll root.
    Object *path[32];
    int count = 0;
    Object *node = start;
    while (node && node != host && count < 32) {
        path[count++] = node;
        node = Parent(node);
    }
    if (node != host) return NULL;
    Object *best = NULL;
    int rank = 3;
    while (count) {
        node = path[--count];
        if (node == inside) break;
        int priority = 3;
        for (int i = 0; i < 3; i++) if (node == preferred[i]) { priority = i; break; }
        Bounds b;
        if ((!best || priority < rank) && UnityIsActiveInHierarchy(node) &&
            Measure(node, camera, &b) && b.max - b.min <= width*.99) {
            best = node;
            rank = priority;
        }
        if (Component(node, scrollType, "GetComponent")) {
            *scrollRoot = node;
            break;
        }
    }
    return best;
}

static void Gate(Dock *d, Object *clock, bool hide) {
    Object *group = Target(d->gate);
    if (group && (!hide || Transform(group) != clock)) {
        float alpha = 1;
        UnitySetProperty(group, "set_alpha", &alpha);
        Hold(&d->gate, NULL);
        group = NULL;
    }
    if (hide && !group) {
        group = Ensure(clock, FindClass("UnityEngine", "CanvasGroup"));
        Hold(&d->gate, group);
    }
    if (hide && d->gate) {
        float alpha = 0;
        UnitySetProperty(group, "set_alpha", &alpha);
    }
}

// Staged only between EncounterTooltip.onFrame and DockTick on the same stack.
// The auxiliary controller and disabled docking keep the normal right entrance.
typedef struct { Object *controller, *rect; float showX, offset; bool consumed; } Entrance;
static Entrance staged[3];
static unsigned stagedCount;

bool BPPTooltipStageEntrance(Object *controller, Object *rect, float showX, float offset) {
    if (!controller || !rect || stagedCount == 3) return false;
    staged[stagedCount++] = (Entrance){controller,rect,showX,offset,false};
    return true;
}

static bool Anchored(Object *rect, float point[2]) {
    return Unpack(Get(rect,"get_anchoredPosition"),"Vector2",point,2*sizeof(float)) &&
        isfinite(point[0]) && isfinite(point[1]);
}

static void AnchorX(Object *rect, float x) {
    float point[2];
    if (isfinite(x) && Anchored(rect,point) && fabsf(point[0]-x) >= .01f) {
        point[0] = x;
        UnitySetProperty(rect,"set_anchoredPosition",point);
    }
}

static void Conceal(Dock *d, bool hidden) {
    if (d->concealed == hidden) return;
    d->concealed = hidden;
    BPPConcealDockTransition(Target(d->controller),hidden);
}

static void Restore(Dock *d) {
    Object *scroll = Target(d->scroll);
    float point[2];
    if (d->wroteScroll && scroll != Target(d->node) && Anchored(scroll,point) &&
        fabsf(point[0]-d->lastScrollX) < .01f) AnchorX(scroll,d->showX);
    Hold(&d->scroll,NULL);
    d->wroteScroll = false;
    d->nativeSlide = 0;
    Object *node = Target(d->node);
    Vec3 current;
    if (d->moved && Local(node, &current) && fabs(current.x - d->applied.x) < .01) {
        current.x = d->home.x;
        current.y += d->home.y - d->applied.y;
        Place(node, current);
    }
    if (d->layout) {
        bool ignore = false;
        UnitySetProperty(Target(d->layout), "set_ignoreLayout", &ignore);
        Hold(&d->layout, NULL);
    }
    Gate(d, NULL, false);
    Hold(&d->node, NULL);
    d->moved = false;
}

static void Clear(Dock *d) {
    Restore(d);
    Conceal(d,false);
    Hold(&d->controller, NULL);
    Hold(&d->data, NULL);
    *d = (Dock){.opening = NAN};
}

static void IgnoreLayout(Dock *d, Object *node) {
    if (d->layout || !Component(Parent(node), FindClass("UnityEngine.UI", "LayoutGroup"), "GetComponent")) return;
    Object *element = Ensure(node, FindClass("UnityEngine.UI", "LayoutElement"));
    if (element && !UnityUnboxBool(Get(element, "get_ignoreLayout"))) {
        Hold(&d->layout, element);
        bool ignore = true;
        if (d->layout) UnitySetProperty(element, "set_ignoreLayout", &ignore);
    }
}

static double RefineInset(Object *clock, Object *camera, Bounds column) {
    Bounds ring;
    double edge = column.min;
    if (UnityIsActiveInHierarchy(clock) && Measure(clock, camera, &ring)) edge = fmin(edge, ring.min);
    return BPPTooltipDockInsetPixels(edge, safeLeft, width, .02, .12);
}

static bool Verify(Bounds home, Bounds landed, double dx) {
    return fabs(Center(landed) - Center(home) - dx) <= 8 && fabs(landed.y - home.y) <= 8;
}

static bool Mirror(Dock *d, Object *node, Object *camera, Object *clock, Bounds *bounds) {
    Vec3 pos;
    if (!Local(node, &pos)) return false;
    double dx = BPPTooltipMirrorDelta(width, bounds->min, bounds->max);
    if (!dx) return Center(*bounds) < width/2;
    IgnoreLayout(d, node);
    Bounds home = *bounds;
    Vec3 current = pos;
    for (int attempt = 0; attempt < 3; attempt++) {
        const float step = 60;
        Bounds a, b, base = *bounds;
        Place(node, (Vec3){current.x + step, current.y, current.z});
        if (!Measure(node, camera, &a)) break;
        Place(node, (Vec3){current.x, current.y + step, current.z});
        if (!Measure(node, camera, &b)) break;
        double ax = Center(a) - Center(base), bx = Center(b) - Center(base);
        double target = Center(home) + dx - Center(base);
        double inset = 0; // Each retry measures the unadjusted mirror first.
        for (int pass = 0; pass < 2; pass++) {
            BPPTooltipProbes p = BPPTooltipSolveProbes(ax, a.y - base.y, bx, b.y - base.y, target + inset);
            Vec3 next = {current.x + step*p.a, current.y + step*p.b, current.z};
            if (!isfinite(next.x) || !isfinite(next.y)) goto rollback;
            Place(node, next);
            if (!Measure(node, camera, bounds)) goto rollback;
            if (!pass) {
                inset = RefineInset(clock, camera, *bounds);
            } else {
                current = next;
            }
        }
        if (Verify(home, *bounds, dx + inset) && Center(*bounds) < width/2) {
            d->home = pos;
            d->rest = d->applied = current;
            d->restingBounds = *bounds;
            d->screenWidth = width;
            d->inset = safeLeft;
            d->moved = true;
            return true;
        }
    }
rollback:
    Place(node, pos);
    if (!d->failed) BPPDebugLog(@"dock", @"probe rollback");
    d->failed = true;
    return false;
}

static Object *Child(Object *node, int32_t index) {
    void *args[] = {&index};
    return Call(Method(unity.object_get_class(node), "GetChild", 1), node, args, NULL);
}

static Object *MainSize(Object *node, int depth) {
    if (!node || depth > 12) return NULL;
    if ([UnityManagedString(Get(node, "get_name")) isEqual:@"MainSize"]) return node;
    int32_t count = 0;
    UnityUnboxInt32(Get(node, "get_childCount"), &count);
    for (int32_t i = 0; i < count; i++) {
        Object *found = MainSize(Child(node, i), depth + 1);
        if (found) return found;
    }
    return NULL;
}

static void RestoreBoard(void) {
    Object *node = Target(content);
    Vec3 pos;
    if (shift.active && Local(node, &pos) && BPPMonsterBoardOwns(shift, pos.x)) {
        pos.x = shift.homeX;
        Place(node, pos);
    }
    shift = (BPPMonsterBoardShift){0};
    Hold(&content, NULL);
}

static Object *Board(Object *controller) {
    Object *board = UnityFieldObject(controller, "_monsterBoardTooltip");
    return UnityIsActiveInHierarchy(board) ? board : NULL;
}

static void MoveBoard(Object *owner, Object *board, double right, double now) {
    Object *node = Target(content);
    if (!board || !right) {
        if (BPPMonsterBoardShouldRestore(UnityIsActiveInHierarchy(node), now - lastLeft)) RestoreBoard();
        return;
    }
    lastLeft = now;
    Object *root = Transform(board);
    if (!Descendant(node, root)) {
        RestoreBoard();
        node = MainSize(root, 0);
        Hold(&content, node);
    }
    if (!content || !UnityIsActiveInHierarchy(node) ||
        Component(Parent(node), FindClass("UnityEngine.UI", "LayoutGroup"), "GetComponent")) return;
    Object *camera = Camera(node);
    __block double min = INFINITY, max = -INFINITY;
    void (^include)(Object *) = ^(Object *item) {
        Bounds rect;
        if (UnityIsActiveInHierarchy(item) && Descendant(item, node) && Measure(item, camera, &rect)) {
            min = fmin(min, rect.min);
            max = fmax(max, rect.max);
        }
    };
    int32_t count = 0;
    UnityUnboxInt32(Get(node, "get_childCount"), &count);
    for (int32_t i = 0; i < count; i++) include(Child(node, i));
    include(Transform(UnityFieldObject(board, "_carpetImage")));
    include(Transform(UnityFieldObject(board, "_healthText")));
    include(Transform(Member(owner, "headerParent", "get_headerParent")));
    Object *reward = Member(owner, "monsterRewardTooltip", "get_monsterRewardTooltip");
    include(Transform(Member(reward, "parent", "get_parent")));
    include(Transform(Member(reward, "rewardsParent", "get_rewardsParent")));
    include(UnityFieldObject(board, "_skillParent"));
    const char *collections[] = {"_sockets", "_activeSkills", "_activeCards"};
    for (int i = 0; i < 3; i++) {
        Object *list = UnityFieldObject(board, collections[i]);
        for (NSValue *value in UnityObjectsInList(list, FindClass("System", "Object"))) {
            Object *item = value.pointerValue;
            include(i ? Member(item, "ParentRect", "get_ParentRect") : item);
        }
    }
    double dx = BPPMonsterBoardOffset(width, safeRight, right, min, max);
    Vec3 pos;
    if (fabs(dx) < .5 || !Local(node, &pos)) return;
    // Measure the local X axis alone. Native board animations retain Y and Z.
    Vec3 before, after;
    if (!Vector(Get(node, "get_position"), &before) || !Project(camera, &before)) return;
    Place(node, (Vec3){pos.x + 60, pos.y, pos.z});
    bool measured = Vector(Get(node, "get_position"), &after) && Project(camera, &after);
    Place(node, pos);
    if (!measured || fabs(after.x - before.x) < .001) return;
    float next = pos.x + dx*60/(after.x - before.x);
    if (!isfinite(next)) return;
    BPPMonsterBoardMove(&shift, pos.x, next);
    pos.x = next;
    Place(node, pos);
}

static void Sample(double now) {
    for (int i = 0; i < 2; i++) {
        ClassInfo *type = FindClass("UnityEngine.InputSystem", i ? "Touchscreen" : "Pointer");
        Object *device = UnityStaticGetter(type, "get_current");
        if (i) device = Get(device, "get_primaryTouch");
        Object *press = Get(device, "get_press");
        if (!UnityUnboxBool(Get(press, "get_isPressed")) &&
            !UnityUnboxBool(Get(press, "get_wasReleasedThisFrame"))) continue;
        float point[2];
        if (Unpack(Get(Get(device, "get_position"), "ReadValue"), "Vector2", point, sizeof(point)) &&
            point[0] > 0 && point[0] <= width) {
            tap = (BPPTooltipTap){point[0], now};
            return;
        }
    }
    ClassInfo *input = FindClass("UnityEngine", "Input");
    int32_t count = 0, button = 0;
    UnityUnboxInt32(UnityStaticGetter(input, "get_touchCount"), &count);
    void *args[] = {&button};
    Vec3 mouse;
    if ((count > 0 || UnityUnboxBool(Call(Method(input, "GetMouseButton", 1), NULL, args, NULL))) &&
        Vector(UnityStaticGetter(input, "get_mousePosition"), &mouse) && mouse.x > 0 && mouse.x <= width)
        tap = (BPPTooltipTap){mouse.x, now};
}

// Detours only notify the coordinator. Never traverse layout from a reentrant native callback.
// 1.0.14 (13629) AAPCS64: x0=self, x1=controller, x2=anchor, s0..s2=offset, w3=screenSpace, x4=method.
_Static_assert(sizeof(Vec3) == 12 && offsetof(Vec3, x) == 0 && offsetof(Vec3, y) == 4 &&
               offsetof(Vec3, z) == 8, "ARM64 Vector3 HFA");
typedef void (*PositionFn)(Object *, Object *, Object *, Vec3, uint8_t, const MethodInfo *);
typedef void (*PolicyFn)(Object *, Object *, const MethodInfo *);
typedef void (*FadeFn)(Object *, const MethodInfo *);
enum Hook { Position, Late, Show, Fade, Start, Complete, HookCount };
static void *original[HookCount];
static GCHandle pendingAnchor, pendingOwner;
static bool accepting;

static void Notify(Object *controller, enum Hook event) {
    if (!pthread_main_np() || !accepting) return;
    if (event == Position || event == Late) intercepted = true;
    if (event != Late) BPPTooltipArm(&pace);
    for (int i = 0; i < 2; i++) {
        Dock *d = &docks[i];
        if (!controller || Target(d->controller) != controller) continue;
        if (event == Start || event == Fade) {
            if (i == 0) {
                Object *parent = UnityStaticProperty(FindClass("TheBazaar", "Data"), "TooltipParentComponent");
                if (UnityUnboxBool(Get(parent, "get_IsCardToCardTransitionActive"))) continue;
            }
            d->fade.closing = true;
            d->fade.shown = false;
        } else if (event == Show) {
            d->fade = (BPPTooltipFade){.shown = true};
        } else if (event == Complete && d->fade.closing) {
            d->fade.complete = true;
        }
    }
}

static void OnPosition(Object *self, Object *controller, Object *anchor, Vec3 offset,
                       uint8_t screenSpace, const MethodInfo *method) {
    ((PositionFn)original[Position])(self, controller, anchor, offset, screenSpace, method);
    Notify(controller, Position);
    if (pthread_main_np() && accepting && anchor) {
        Hold(&pendingOwner, controller);
        Hold(&pendingAnchor, screenSpace ? NULL : anchor);
    }
}

#define POLICY_HOOK(name, event) \
static void name(Object *self, Object *controller, const MethodInfo *method) { \
    ((PolicyFn)original[event])(self, controller, method); \
    Notify(controller, event); \
}
POLICY_HOOK(OnLate, Late)
POLICY_HOOK(OnShow, Show)
// Sample the transition before native fade code can finish synchronously.
static void OnFade(Object *self, Object *controller, const MethodInfo *method) {
    Notify(controller, Fade);
    ((PolicyFn)original[Fade])(self, controller, method);
}

static void OnStart(Object *self, const MethodInfo *method) {
    Notify(self, Start);
    ((FadeFn)original[Start])(self, method);
}

static void OnComplete(Object *self, const MethodInfo *method) {
    ((FadeFn)original[Complete])(self, method);
    Notify(self, Complete);
}

static bool Region(const void *pointer, size_t length, vm_prot_t required) {
    typedef kern_return_t (*Query)(vm_map_t, mach_vm_address_t *, mach_vm_size_t *, vm_region_flavor_t,
                                   vm_region_info_t, mach_msg_type_number_t *, mach_port_t *);
    Query query = (Query)dlsym(RTLD_DEFAULT, "mach_vm_region");
    if (!query || !pointer) return false;
    mach_vm_address_t start = (uintptr_t)pointer, address = start;
    mach_vm_size_t size = 0;
    vm_region_basic_info_data_64_t region;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    kern_return_t result = query(mach_task_self(), &address, &size, VM_REGION_BASIC_INFO_64,
                                 (vm_region_info_t)&region, &count, &object);
    if (object) mach_port_deallocate(mach_task_self(), object);
    return result == KERN_SUCCESS && (region.protection & required) == required &&
        address <= start && size >= length && start - address <= size - length;
}

static bool Framework(const void *pointer) {
    Dl_info image;
    return dladdr(pointer, &image) && strstr(image.dli_fname ?: "", "UnityFramework");
}

static _Atomic(const char *) health = "pending";

const char *BPPTooltipDockHealthStatus(void) {
    return health;
}

static bool Compatible(void) {
    NSBundle *app = NSBundle.mainBundle;
    NSString *version = [app objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    NSString *build = [app objectForInfoDictionaryKey:@"CFBundleVersion"];
    if (!(([version isEqual:@"1.0.14"] && [build isEqual:@"13629"]) ||
          ([version isEqual:@"1.0.15"] && [build isEqual:@"13671"]))) {
        health = "degraded-unsupported";
        return false;
    }
    health = "degraded-guard";
    const uint8_t *lookup = (const uint8_t *)unity.object_get_virtual_method;
    if (!Framework(lookup) || !Region(lookup, 4, VM_PROT_READ)) return false;
    uint32_t branch;
    memcpy(&branch, lookup, 4);
    if ((branch & 0xfc000000) != 0x14000000) return false;
    const uint32_t expected[] = {0xf9400008, 0x7940a269, 0x8b091108, 0x91050108, 0xf9400114};
    const uint8_t *code = lookup + ((int32_t)(branch << 6) >> 4) + 0xc0;
    return Framework(code) && Region(code, sizeof(expected), VM_PROT_READ) &&
        !memcmp(code, expected, sizeof(expected));
}

static bool Install(ClassInfo *type, Object *instance, enum Hook id, const char *name,
                    int arity, uint16_t expected, void *replacement) {
    if (original[id]) return true;
    if (!type || !unity.class_is_inited(type)) return false;
    const MethodInfo *m = Method(type, name, arity);
    if (!m || !(unity.method_get_flags(m, NULL) & 0x40) ||
        !Region(m, 0x52, VM_PROT_READ)) return false;
    uint16_t slot;
    memcpy(&slot, (const uint8_t *)m + 0x50, sizeof(slot));
    if (slot != expected) return false;
    struct Entry { void *fn; const MethodInfo *method; };
    struct Entry *entry = (void *)((uint8_t *)type + 0x138 + slot*16);
    if (!Region(entry, sizeof(*entry), VM_PROT_READ | VM_PROT_WRITE) ||
        entry->method != (instance ? unity.object_get_virtual_method(instance, m) : m) ||
        !entry->fn || !Framework(entry->fn)) return false;
    original[id] = entry->fn;
    entry->fn = replacement;
    return true;
}

static void Hooks(Object *controller, double now) {
    static int attempts, previous = -1;
    static double retry;
    if (!controller || installed || attempts >= 5 || now < retry) return;
    retry = now + 2;
    attempts++;
    int mask = 0;
    if (Compatible()) {
        ClassInfo *strategy = FindClass("TheBazaar.UI.Tooltips", "MobileTooltipPositioningStrategy");
        ClassInfo *policy = FindClass("TheBazaar.UI.Tooltips", "MobileTooltipLifecyclePolicy");
        ClassInfo *type = unity.object_get_class(controller);
        Install(strategy, NULL, Position, "PositionTooltip", 4, 4, OnPosition);
        Install(strategy, NULL, Late, "LatePositionAdjust", 1, 7, OnLate);
        Install(policy, NULL, Show, "OnShow", 1, 4, OnShow);
        Install(policy, NULL, Fade, "OnFadeOut", 1, 5, OnFade);
        Install(type, controller, Start, "StartTooltipFadeOut", 0, 13, OnStart);
        Install(type, controller, Complete, "OnFadeOutComplete", 0, 10, OnComplete);
        for (int i = 0; i < HookCount; i++) if (original[i]) mask |= 1 << i;
    } else {
        attempts = 5;
    }
    installed = mask == (1 << HookCount) - 1;
    if (installed) health = "ok";
    if (mask != previous) BPPDebugLog(@"dock", [NSString stringWithFormat:@"hooks=%d", mask]);
    previous = mask;
}

static double Opening(Object *controller, Object *card, Object *board, double now) {
    Object *anchor = Target(pendingOwner) == controller ? Target(pendingAnchor) : NULL;
    if (board && (anchor ? Descendant(anchor, Transform(board)) : docks[0].controller != 0))
        return BPPTooltipBoardSelection(NAN, docks[0].opening, docks[0].moved, width);
    double x = BPPTooltipRecent(tap, now);
    if (anchor) {
        Vec3 world;
        Object *camera = UnityStaticGetter(FindClass("UnityEngine", "Camera"), "get_main");
        if (camera && Vector(Get(anchor, "get_position"), &world) && Project(camera, &world))
            return BPPTooltipSelectionX(x, world.x, width);
    }
    if (card) {
        Object *lookup = UnityStaticProperty(FindClass("TheBazaar", "Data"), "CardAndSkillLookup");
        if (lookup) {
            void *args[] = {card};
            Object *node = Transform(Call(Method(unity.object_get_class(lookup), "GetCardController", 1),
                                          lookup, args, NULL));
            Bounds b;
            if (UnityIsActiveInHierarchy(node) && Measure(node, Camera(node), &b))
                return BPPTooltipSelectionX(x, Center(b), width);
        }
    }
    return x;
}

// Column stops at the first ScrollRect, so its transform may be the column
// itself or a descendant. Never apply a secondary scroll's tween to a sibling.
static Object *Scroll(Dock *d, Object *controller, Object *node, Object *root, Entrance *entrance) {
    Object *rect = entrance ? entrance->rect : Transform(Get(controller,"get_MobileSecondaryTooltipScrollRect"));
    if (!entrance && root && (!UnityIsActiveInHierarchy(rect) || !Descendant(rect,node))) rect = root;
    if (!UnityIsActiveInHierarchy(rect) || (node && rect != node && !Descendant(rect,node))) return NULL;
    DockRect bounds;
    if (!Unpack(Get(rect,"get_rect"),"Rect",&bounds,sizeof(bounds)) ||
        !isfinite(bounds.width) || bounds.width <= 0) return NULL;
    d->distance = bounds.width;
    d->showX = entrance ? entrance->showX : -bounds.width;
    if (!entrance) {
        ClassInfo *animator = FindClass("TheBazaar.UI.Tooltips","MobileTooltipFadeAnimator");
        const MethodInfo *show = Method(animator,"GetShowXPosition",2);
        float offset = 0, x;
        if (show && (unity.method_get_flags(show,NULL) & 0x10) &&
            UnityUnboxFloat(Call(show,NULL,(void *[]){rect,&offset},NULL),&x) && isfinite(x))
            d->showX = x;
    }
    Hold(&d->scroll,rect);
    return rect;
}

// Never infer the animation from our own mirrored position. For an ancestor
// column, leave it at rest and replace the child's +slide with -slide.
static void PositionSlide(Dock *d, double now, bool managed, bool hidden) {
    Object *node = Target(d->node);
    Object *scroll = Target(d->scroll);
    float point[2];
    bool anchored = scroll && Anchored(scroll,point);
    if (d->left && !d->reveal.fromRight && !managed && anchored)
        d->nativeSlide = BPPDockReadSlide(point[0],d->showX,d->wroteScroll ? d->lastScrollX : NAN,d->nativeSlide);
    float travel = d->left ? BPPDockLeftTravel(&d->reveal,now,d->distance,d->nativeSlide,
        managed ? d->slide : NAN,hidden,d->fade.closing) : d->slide;
    if (d->moved) {
        Vec3 pos;
        if (!Local(node,&pos)) return;
        d->applied = d->rest;
        if (!scroll || scroll == node) d->applied.x = BPPDockSlideX(d->rest.x,travel,true);
        if (fabsf(pos.x-d->applied.x) >= .01f) {
            pos.x = d->applied.x;
            Place(node,pos);
        }
    }
    if (anchored) {
        if (scroll == node) {
            if (!Anchored(scroll,point)) return;
            d->lastScrollX = point[0];
        } else {
            d->lastScrollX = BPPDockSlideX(d->showX,travel,d->left);
            AnchorX(scroll,d->lastScrollX);
        }
        d->wroteScroll = true;
    }
}

void BPPTooltipDockBeforeRender(void) {
    if (!accepting || !pthread_main_np()) return;
    for (unsigned i = 0; i < 2; i++) {
        Dock *d = &docks[i];
        if ((!d->moved && !d->recheckRight) || d->reveal.pending) continue;
        // Layout may have overwritten X after the pre-render pass. Replay only
        // the committed pose, without sampling the tween or advancing its clock.
        Object *node = Target(d->node);
        Vec3 pos;
        if (d->moved && Local(node,&pos) && fabsf(pos.x-d->applied.x) >= .01f) {
            pos.x = d->applied.x;
            Place(node,pos);
        }
        Object *scroll = Target(d->scroll);
        if (d->wroteScroll && scroll && scroll != node) AnchorX(scroll,d->lastScrollX);
    }
}

static double Apply(Dock *d, Object *controller, Object *host, Object *board,
                    BPPTooltipPositionPreset preset, double now, bool visible) {
    Object *tracked = Target(d->controller);
    if (!visible) controller = tracked;
    if (!controller) { Clear(d); return 0; }
    Object *card = Get(controller, "get_CurrentCard");
    Object *tooltip = Get(controller, "get_CurrentTooltipData");
    Object *data = tooltip ?: card;
    bool same = tracked == controller;
    bool newCard = card && d->cardIdentity && d->cardIdentity != (uintptr_t)card;
    bool changed = !same || newCard || Target(d->data) != data;
    bool fresh = d->fade.shown;
    // During unbind CurrentCard may outlive CurrentTooltipData for a frame.
    // Falling back to that old card is not a new presentation.
    bool lostTooltip = same && !newCard && d->hadTooltip && !tooltip && !fresh;
    bool bound = !lostTooltip && (data || Board(controller));
    // Ignore old callbacks only while masked. After reveal, a real dismissal
    // can arrive before visibility or binding changes.
    if (same && !newCard && !d->fade.deadline &&
        BPPDockIncomingCard(&d->reveal,visible,bound)) {
        d->fade = (BPPTooltipFade){0};
        fresh = false;
    }
    bool active = UnityIsActiveInHierarchy(controller);
    float alpha = NAN;
    if (same && (d->fade.closing || !visible || !bound)) {
        Object *group = Member(controller, "tooltipCanvasGroup", "get_PositioningCanvasGroup");
        UnityUnboxFloat(Get(group, "get_alpha"), &alpha);
        if (d->moved) active = active && UnityIsActiveInHierarchy(Target(d->node));
    }
    // Refreshing the same card's description must not cancel an in-flight close.
    bool refresh = same && card && (uintptr_t)card == d->cardIdentity && !fresh && changed;
    BPPDockTracking tracking = !same ? BPPDockUntracked : (d->moved ? BPPDockMirrored : BPPDockNative);
    BPPDockAction action = BPPTooltipFadeStep(&d->fade, tracking, active, visible, bound,
                                             changed && data && !refresh, alpha, now);
    if (action == BPPDockFreeze) {
        // Consume stale entrance writes on either side. The native right
        // tween owns its position throughout dismissal.
        for (unsigned i = 0; i < stagedCount; i++)
            if (staged[i].controller == controller) staged[i].consumed = true;
        d->slide = 0;
        d->reveal = (BPPDockReveal){0};
        if (d->moved) PositionSlide(d,now,false,false);
        return 0;
    }
    if (action == BPPDockClear) {
        Clear(d);
        return 0;
    }
    // An asynchronous description refresh can replace the tooltip object
    // while the same card is still entering. Keep its original side and timer.
    if (refresh) {
        Hold(&d->data,data);
        d->hadTooltip = tooltip != NULL;
        changed = false;
    }
    if (changed || fresh) {
        bool previous = same && d->data;
        bool wasLeft = d->left;
        if (d->moved || docks[1].moved) Sample(now);
        double opening = Opening(controller,card,board,now);
        bool left = BPPTooltipDocksLeft(preset,opening,width);
        Clear(d);
        Hold(&d->controller, controller);
        Hold(&d->data, data);
        d->hadTooltip = tooltip != NULL;
        d->cardIdentity = (uintptr_t)card;
        d->opening = opening;
        d->left = left;
        d->sameSide = previous && wasLeft == left;
        d->reveal = BPPDockBeginReveal(previous,wasLeft,left,now);
        Conceal(d,d->reveal.pending);
        BPPTooltipArm(&pace);
    }
    bool left = BPPTooltipDocksLeft(preset,d->opening,width);
    if (left != d->left) {
        Restore(d);
        d->left = left;
        d->sameSide = false;
        d->reveal = BPPDockBeginReveal(true,!left,left,now);
        Conceal(d,true);
    }
    Entrance *entrance = NULL;
    for (unsigned i = 0; i < stagedCount; i++)
        if (staged[i].controller == controller) entrance = &staged[i];
    if (!left && !d->reveal.switching && !entrance) return 0;

    Object *clock = Transform(Member(controller,"cooldownClock","get_cooldownClock"));
    Object *scroll = Target(d->scroll);
    if (d->moved && (d->screenWidth != width || d->inset != safeLeft ||
        !UnityIsActiveInHierarchy(Target(d->node)) ||
        (entrance && (scroll != entrance->rect || fabsf(entrance->showX-d->showX) > .1f)))) {
        Restore(d);
        scroll = NULL;
    }
    if (left && !d->moved) {
        Object *camera = Camera(Transform(controller));
        Object *root = NULL;
        Object *node = Column(controller,host,camera,&root);
        if (!node) goto waiting;
        Hold(&d->node,node);
        scroll = Scroll(d,controller,node,root,entrance);
        float point[2];
        bool anchored = scroll && Anchored(scroll,point);
        if (anchored) {
            d->nativeSlide = (entrance || d->reveal.fromRight) ? 0 : BPPDockNativeSlide(point[0],d->showX);
            AnchorX(scroll,d->showX);
        }
        // Only the settled show pose participates in probing, inset and board avoidance.
        Bounds b, ring;
        if (!Measure(node,camera,&b) || !Mirror(d,node,camera,clock,&b) || !d->moved) {
            if (anchored) AnchorX(scroll,point[0]);
            Restore(d);
            goto waiting;
        }
        bool hide = UnityIsActiveInHierarchy(clock) && Measure(clock,camera,&ring) &&
            (ring.min < safeLeft - 1 || !BPPTooltipClockReady(true,Center(b),ring.min,ring.max,width));
        Gate(d,clock,hide);
        d->wroteScroll = anchored && Anchored(scroll,point);
        if (d->wroteScroll) d->lastScrollX = point[0];
    } else if (!left && (!scroll || (entrance && scroll != entrance->rect))) {
        scroll = Scroll(d,controller,NULL,NULL,entrance);
        if (!scroll) goto waiting;
        Gate(d,NULL,false);
    }

    bool hidden = false;
    if (left && !d->reveal.exposed) {
        Object *group = Member(controller,"tooltipCanvasGroup","get_PositioningCanvasGroup");
        UnityUnboxFloat(Get(group,"get_alpha"),&alpha);
        hidden = alpha <= .01f || BPPTooltipWaitingForReveal(controller);
    }
    if (!left) BPPDockConcealed(&d->reveal,true,now);
    d->recheckRight = !left && (d->reveal.switching || d->slide > 0 || (entrance && entrance->offset > 0));
    if (entrance && entrance->rect == scroll) entrance->consumed = true;
    d->slide = entrance && !d->sameSide ? entrance->offset : 0;
    if (!left && d->reveal.switching) {
        if (d->slide > 0) d->reveal.switching = false;
        else {
            d->slide = BPPDockSwitchSlide(d->reveal,d->distance,now);
            if (d->slide <= .01f) d->reveal.switching = false;
        }
    }
    PositionSlide(d,now,entrance != NULL,hidden);
    Conceal(d,false);
    Bounds b = d->restingBounds;
    return left && BPPMonsterBoardIsLeftColumn(width,b.min,b.max) ? b.max : 0;
waiting:
    Conceal(d,BPPDockConcealed(&d->reveal,false,now));
    Gate(d,clock,d->concealed && UnityIsActiveInHierarchy(clock));
    return 0;
}

void BPPTooltipDockTick(Object *parent, Object *primary, BOOL visible, double now) {
    static int state = -1;
    static bool wasVisible;
    BOOL native = NO;
    BPPTooltipPositionPreset preset = BPPTooltipPreset();
    if (parent) UnityFieldBool(parent, "_loadedLeftSideMobileTooltip", &native);
    int next = !parent ? 3 : native ? 4 : (int)preset;
    if (next != state) {
        BPPDebugLog(@"dock", [NSString stringWithFormat:@"state=%d", next]);
        BPPTooltipArm(&pace);
        state = next;
    }
    accepting = parent && !native && preset != BPPTooltipRight;
    if (!accepting) {
        Clear(&docks[0]);
        Clear(&docks[1]);
        RestoreBoard();
        tap = (BPPTooltipTap){0};
        wasVisible = false;
        goto done;
    }
    docks[0].recheckRight = docks[1].recheckRight = false;
    Hooks(primary, now);
    ClassInfo *screen = FindClass("UnityEngine", "Screen");
    int32_t pixels = 0;
    if (!UnityUnboxInt32(UnityStaticGetter(screen, "get_width"), &pixels) || pixels <= 0) goto done;
    if (width != pixels || visible != wasVisible) BPPTooltipArm(&pace);
    width = pixels;
    wasVisible = visible;
    if (!docks[0].moved && !docks[1].moved) Sample(now);
    if (!BPPTooltipAdvance(&pace, installed && intercepted) && !content && !docks[0].gate && !docks[1].gate &&
        !docks[0].fade.closing && !docks[1].fade.closing && !stagedCount &&
        !docks[0].reveal.pending && !docks[1].reveal.pending &&
        !docks[0].reveal.switching && !docks[1].reveal.switching)
        goto done;
    DockRect safe;
    safeLeft = safeRight = 0;
    if (Unpack(UnityStaticGetter(screen, "get_safeArea"), "Rect", &safe, sizeof(safe)) &&
        safe.x >= 0 && safe.width > 0 && safe.x + safe.width <= width + 1) {
        safeLeft = safe.x;
        safeRight = fmax(0, width - safe.x - safe.width);
    }
    Object *host = Transform(parent);
    Object *secondary = Get(parent, "get_SecondaryCardTooltipController");
    Object *board = Board(primary);
    Object *owner = board ? primary : secondary;
    double right = Apply(&docks[0], primary, host, NULL, preset, now, visible);
    Object *hider = Get(secondary, "get_CanvasHiderComponent");
    bool shown = secondary && secondary != primary && (!hider || UnityUnboxBool(Get(hider, "IsVisible")));
    right = fmax(right, Apply(&docks[1], secondary, host, board, preset, now, shown));
    if (right || content) MoveBoard(owner, board ?: Board(secondary), right, now);
done:
    for (unsigned i = 0; i < stagedCount; i++) {
        Entrance *e = &staged[i];
        if (!e->consumed) AnchorX(e->rect,e->showX + e->offset);
        *e = (Entrance){0};
    }
    stagedCount = 0;
    Hold(&pendingAnchor, NULL);
    Hold(&pendingOwner, NULL);
}
