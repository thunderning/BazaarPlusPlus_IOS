#import "HistoryMenu.h"
#import "CoreWebHost.h"
#import "GameFrameSchedule.h"

// All Unity references crossing a frame are GC handles. Nothing is inserted in the
// game's data provider, navigation callbacks, active element list or ToggleGroup.
typedef struct {
    GCHandle menu, pool, root, toggle, fade, sprite, texture;
} HistoryTile;

static Object *Target(GCHandle handle) {
    return handle ? unity.gchandle_get_target(handle) : NULL;
}

static void Discard(HistoryTile *tile) {
    UnityDestroyImmediate(Get(Target(tile->root), "get_gameObject"));
    UnityDestroyImmediate(Target(tile->sprite));
    UnityDestroyImmediate(Target(tile->texture));
    GCHandle handles[] = {tile->menu, tile->pool, tile->root, tile->toggle,
                          tile->fade, tile->sprite, tile->texture};
    for (size_t i = 0; i < sizeof(handles)/sizeof(handles[0]); ++i)
        if (handles[i]) unity.gchandle_free(handles[i]);
    *tile = (HistoryTile){0};
}

static Object *Component(Object *go, const char *method, ClassInfo *type) {
    if (!go || !type) return NULL;
    Object *arg = unity.type_get_object(unity.class_get_type(type));
    return arg ? Call(Overload(unity.object_get_class(go), method, 1, 0, FindClass("System", "Type")),
                      go, (void *[]){arg}, NULL) : NULL;
}

static Object *DonorTransform(Object *pool) {
    Object *elements = UnityFieldObject(pool, "_activeElements") ?: Get(pool, "GetActiveElements");
    ClassInfo *type = FindClass("TheBazaar.UI.Menu", "SceneSelectOptionContainer");
    ClassInfo *goType = FindClass("UnityEngine", "GameObject");
    for (NSValue *entry in UnityObjectsInList(elements, FindClass("UnityEngine", "Object"))) {
        Object *element = entry.pointerValue;
        Object *go = UnityIsKind(element, goType) ? element : Get(element, "get_gameObject");
        Object *donor = Component(go, "GetComponent", type);
        if (UnityIsActiveInHierarchy(donor)) return Get(donor, "get_transform");
    }
    return NULL;
}

// Draw an original history glyph. No game sprites or Android art are bundled.
static NSData *HistoryGlyph(void) {
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc]
        initWithSize:CGSizeMake(128, 128) format:format];
    return [renderer PNGDataWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextRef c = context.CGContext;
        CGContextSetRGBStrokeColor(c, 1, .83, .48, 1);
        CGContextSetRGBFillColor(c, .26, .13, .09, 1);
        CGContextSetLineJoin(c, kCGLineJoinRound);
        CGContextSetLineCap(c, kCGLineCapRound);
        CGContextSetLineWidth(c, 6);
        for (int x = 10; x <= 64; x += 54) {
            UIBezierPath *page = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(x, 24, 54, 76)
                                                           cornerRadius:9];
            [page fill];
            [page stroke];
        }
        CGContextStrokeLineSegments(c, (CGPoint[]){{25,46},{49,46},{25,61},{49,61},{25,76},{40,76}}, 6);
        CGContextSetRGBFillColor(c, .12, .34, .52, 1);
        CGContextAddEllipseInRect(c, CGRectMake(62, 58, 58, 58));
        CGContextDrawPath(c, kCGPathFillStroke);
        CGContextMoveToPoint(c, 91, 71);
        CGContextAddLineToPoint(c, 91, 87);
        CGContextAddLineToPoint(c, 102, 93);
        CGContextStrokePath(c);
    }];
}

static Object *CreateIcon(HistoryTile *tile) {
    ClassInfo *byteType = FindClass("System", "Byte");
    ClassInfo *textureType = FindClass("UnityEngine", "Texture2D");
    const MethodInfo *init = Overload(textureType, ".ctor", 2, 0, FindClass("System", "Int32"));
    const MethodInfo *load = Overload(FindClass("UnityEngine", "ImageConversion"), "LoadImage", 2, 0, textureType);
    const MethodInfo *create = Overload(FindClass("UnityEngine", "Sprite"), "Create", 3, 0, textureType);
    if (!byteType || !init || !load || !create) return NULL;
    NSData *png = HistoryGlyph();
    Object *bytes = png.length ? unity.array_new(byteType, png.length) : NULL;
    Object *texture = bytes ? unity.object_new(textureType) : NULL;
    if (!texture) return NULL;
    memcpy((uint8_t *)bytes + unity.array_object_header_size(), png.bytes, png.length);
    int32_t size = 128;
    BOOL ok;
    Call(init, texture, (void *[]){&size, &size}, &ok);
    if (!ok) return NULL;
    tile->texture = unity.gchandle_new(texture, false);
    if (!UnityUnboxBool(Call(load, NULL, (void *[]){texture, bytes}, NULL))) return NULL;
    float rect[] = {0, 0, size, size}, pivot[] = {.5f, .5f};
    Object *sprite = Call(create, NULL, (void *[]){texture, rect, pivot}, NULL);
    if (sprite) tile->sprite = unity.gchandle_new(sprite, false);
    return sprite;
}

static BOOL IsVisual(Object *component) {
    ClassInfo *type = unity.object_get_class(component);
    const char *name = unity.class_get_name(type);
    if (!name) return NO;
    // Only keep passive Unity and TMP components. Reject custom subclasses as well.
    return (type == FindClass("UnityEngine", name) &&
            (!strcmp(name, "Transform") || !strcmp(name, "RectTransform") ||
             !strcmp(name, "CanvasRenderer") || !strcmp(name, "CanvasGroup") || !strcmp(name, "Canvas"))) ||
        (type == FindClass("UnityEngine.UI", name) &&
         (UnityIsKind(component, FindClass("UnityEngine.UI", "Graphic")) ||
          UnityIsKind(component, FindClass("UnityEngine.UI", "LayoutGroup")) ||
          UnityIsKind(component, FindClass("UnityEngine.UI", "Shadow")) ||
          !strcmp(name, "LayoutElement") || !strcmp(name, "ContentSizeFitter") ||
          !strcmp(name, "AspectRatioFitter") || !strcmp(name, "Mask") || !strcmp(name, "RectMask2D"))) ||
        (type == FindClass("TMPro", name) && (!strcmp(name, "TextMeshProUGUI") || !strcmp(name, "TMP_SubMeshUI")));
}

static BOOL ConfigureClone(Object *root, HistoryTile *tile) {
    Object *go = Get(root, "get_gameObject");
    Object *active = Get(go, "get_activeSelf");
    if (!active || UnityUnboxBool(active)) return NO;
    ClassInfo *component = FindClass("UnityEngine", "Component");
    ClassInfo *selectable = FindClass("UnityEngine.UI", "Selectable");
    ClassInfo *imageType = FindClass("UnityEngine.UI", "Image");
    ClassInfo *tmp = FindClass("TMPro", "TMP_Text");
    Object *container = Component(go, "GetComponent", FindClass("TheBazaar.UI.Menu", "SceneSelectOptionContainer"));
    if (!container || !component || !selectable) return NO;
    Object *target = Get(UnityFieldObject(container, "_toggle"), "get_targetGraphic");
    Object *text = UnityFieldObject(container, "_text");
    Object *glyph = UnityFieldObject(container, "_icon");
    Object *group = UnityFieldObject(container, "_animationGroup");
    NSArray<NSValue *> *components = UnityComponentsInChildren(root, component);
    // Controllers can depend on a Selectable. Remove those dependencies first.
    NSMutableArray<NSValue *> *controls = [NSMutableArray array];
    for (NSValue *entry in components) {
        Object *item = entry.pointerValue;
        if (UnityIsKind(item, selectable)) [controls addObject:entry];
        else if (!IsVisual(item)) UnityDestroyImmediate(item);
    }
    for (NSValue *entry in controls) UnityDestroyImmediate(entry.pointerValue);

    Object *label = NULL, *background = NULL, *icon = NULL, *fade = NULL;
    bool off = false, on = true;
    // Never mutate a serialized reference unless it belongs to the stripped clone.
    for (NSValue *entry in UnityComponentsInChildren(root, component)) {
        Object *item = entry.pointerValue;
        if (!IsVisual(item)) return NO;
        if (UnityIsKind(item, tmp) && (!label || item == text)) label = item;
        if (UnityIsKind(item, FindClass("UnityEngine", "CanvasGroup")) && (!fade || item == group)) fade = item;
        if (!UnityIsKind(item, imageType)) continue;
        NSString *name = UnityManagedString(Get(item, "get_name"));
        if ([name isEqual:@"Btn_Background"] || (!background && item == target)) background = item;
        if (item == glyph || [name isEqual:@"Btn_Icon"]) icon = item;
        if ([name isEqual:@"Btn_Highlight"]) UnitySetArg(Get(item, "get_gameObject"), "SetActive", &off);
    }
    if (!background || !label || !icon || icon == background) return NO;
    UnitySetArg(go, "set_name", unity.string_new("BPP.History"));
    UnitySetArg(label, "set_text", unity.string_new("对局历史"));
    if (![UnityManagedString(Get(label, "get_text")) isEqual:@"对局历史"]) return NO;
    Object *sprite = CreateIcon(tile);
    if (sprite) {
        UnitySetArg(icon, "set_overrideSprite", NULL);
        UnitySetArg(icon, "set_sprite", sprite);
        UnitySetArg(icon, "set_preserveAspect", &on);
    }
    if (!sprite || Get(icon, "get_sprite") != sprite) UnitySetArg(icon, "set_enabled", &off);
    if (fade) {
        Object *offset = Get(fade, "get_transform");
        UnitySetArg(offset, "set_localScale", (float[]){1, 1, 1});
        UnitySetArg(offset, "set_anchoredPosition", (float[]){0, 0});
        UnitySetArg(fade, "set_alpha", &(float){0});
        UnitySetArg(fade, "set_interactable", &on);
        UnitySetArg(fade, "set_blocksRaycasts", &on);
        tile->fade = unity.gchandle_new(fade, false);
    }

    // A fresh ungrouped Toggle supplies Unity touch/submit handling without retaining
    // scene listeners or installing a version-specific native UnityAction trampoline.
    Object *toggle = Component(go, "AddComponent", FindClass("UnityEngine.UI", "Toggle"));
    if (!toggle || !Method(unity.object_get_class(toggle), "SetIsOnWithoutNotify", 1)) return NO;
    UnitySetArg(toggle, "set_targetGraphic", background);
    UnitySetArg(background, "set_raycastTarget", &on);
    UnitySetArg(toggle, "SetIsOnWithoutNotify", &off);
    if (!Get(toggle, "get_isOn") || Get(toggle, "get_targetGraphic") != background) return NO;
    tile->toggle = unity.gchandle_new(toggle, false);
    return tile->toggle != 0;
}

static BOOL Mount(Object *menu, Object *pool, Object *donor, HistoryTile *tile) {
    Object *parent = Get(donor, "get_parent");
    if (!parent) return NO;
    ClassInfo *type = FindClass("UnityEngine", "GameObject");
    const MethodInfo *ctor = Overload(type, ".ctor", 1, 0, FindClass("System", "String"));
    Object *holder = ctor ? unity.object_new(type) : NULL;
    if (!holder) return NO;
    BOOL ok;
    Call(ctor, holder, (void *[]){unity.string_new("BPP.MenuCloneHolder")}, &ok);
    if (!ok) return NO;
    bool off = false;
    UnitySetArg(holder, "SetActive", &off);
    Object *active = Get(holder, "get_activeSelf");
    // Instantiate under an inactive parent so no donor script can wake before removal.
    Object *root = active && !UnityUnboxBool(active)
        ? UnityCloneInactiveTransform(donor, Get(holder, "get_transform")) : NULL;
    ok = root && ConfigureClone(root, tile);
    if (ok) {
        tile->root = unity.gchandle_new(root, false);
        tile->menu = unity.gchandle_new(menu, false);
        tile->pool = unity.gchandle_new(pool, false);
        ok = tile->root && tile->menu && tile->pool;
        if (ok) Call(Method(unity.object_get_class(root), "SetParent", 2), root, (void *[]){parent, &off}, &ok);
        ok = ok && Get(root, "get_parent") == parent;
    }
    if (!ok) Discard(tile);
    UnityDestroyImmediate(holder);
    return ok;
}

static void ShowLast(Object *root, Object *parent) {
    int32_t index, count;
    if (UnityUnboxInt32(Get(root, "GetSiblingIndex"), &index) &&
        UnityUnboxInt32(Get(parent, "get_childCount"), &count) && index != count - 1)
        Get(root, "SetAsLastSibling");
}

void BPPHistoryMenuTick(Object *menu, NSTimeInterval now, BOOL lowFrequency) {
    static HistoryTile tile;
    static HistoryMenuState state;
    static BOOL warned, waitingForTemplate;
    if (!menu && !tile.root) {
        state = (HistoryMenuState){0};
        return;
    }
    if (menu && !state.shown && !lowFrequency) return;
    BOOL expanded = NO;
    Object *pool = UnityFieldObject(menu, "_pooler");
    const MethodInfo *close = menu ? Method(unity.object_get_class(menu), "OnMenuSelected", 0) : NULL;
    BOOL open = close && UnityFieldBool(menu, "_menuOpen", &expanded) && expanded &&
        UnityIsActiveInHierarchy(pool) && ![CoreWebHost sharedHost].isAnyPanelVisible;
    Object *root = Target(tile.root);
    Object *parent = Get(root, "get_parent");
    Object *toggle = Target(tile.toggle);
    BOOL current = menu && menu == Target(tile.menu) && pool == Target(tile.pool) &&
        parent && Get(toggle, "get_gameObject");
    BOOL tapped = current && state.shown && open && UnityUnboxBool(Get(toggle, "get_isOn"))
        && UnityIsActiveInHierarchy(toggle);
    if (current && open && (lowFrequency || !state.shown || tapped)) {
        Object *donor = DonorTransform(pool);
        if (donor) current = parent == Get(donor, "get_parent");
        else open = NO;
    }
    BOOL shown = state.shown;
    float alpha = state.alpha;
    HistoryMenuAction action = HistoryMenuStep(&state, now, open, tile.root != 0, current, tapped);
    if (action == HistoryMenuDiscard) {
        Discard(&tile);
        return;
    }
    if (action == HistoryMenuMount) {
        Object *donor = DonorTransform(pool);
        if (!donor) {
            if (!waitingForTemplate) NSLog(@"[BPP] navigation history waiting for active scene option");
            waitingForTemplate = YES;
            return;
        }
        waitingForTemplate = NO;
        if (!Mount(menu, pool, donor, &tile)) {
            if (!warned) NSLog(@"[BPP] navigation history template unavailable");
            warned = YES;
            state.retryAt = now + 5;
            return;
        }
        warned = NO;
        root = Target(tile.root);
        parent = Get(root, "get_parent");
        action = HistoryMenuStep(&state, now, true, true, true, false);
        NSLog(@"[BPP] navigation history mounted");
    }
    bool active = action == HistoryMenuShow;
    if (active && (lowFrequency || !shown)) ShowLast(root, parent);
    if (tile.fade && (alpha != state.alpha || active != shown))
        UnitySetArg(Target(tile.fade), "set_alpha", &state.alpha);
    if (root && (active != shown || lowFrequency)) {
        Object *go = Get(root, "get_gameObject");
        if (UnityUnboxBool(Get(go, "get_activeSelf")) != active) UnitySetArg(go, "SetActive", &active);
    }
    if (shown && !active) UnitySetArg(toggle, "SetIsOnWithoutNotify", &(bool){false});
    if (action == HistoryMenuOpen) {
        BOOL closed;
        Call(close, menu, NULL, &closed);
        if (closed) {
            NSLog(@"[BPP] navigation history tapped");
            [[CoreWebHost sharedHost] openHistory];
        }
    }
}
