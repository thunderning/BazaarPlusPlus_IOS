#import "ItemPreviewView.h"
#include <dlfcn.h>
#include <math.h>

typedef struct { float x, y; } PreviewVector;
typedef struct { float r, g, b, a; } PreviewColor;
typedef struct { float cx, cy, cz, ex, ey, ez; } PreviewBounds;

typedef struct {
    GCHandle control;
    GCHandle track;
    GCHandle knob;
} PreviewSwitch;

static void RebuildContentLayout(Object *content) {
    if (!content) return;
    Call(Method(FindClass("UnityEngine", "Canvas"), "ForceUpdateCanvases", 0), NULL, NULL, NULL);
    void *args[] = {content};
    Call(Method(FindClass("TheBazaar.Utilities", "TempoUIUtility"), "ForceRebuildRecursive", 1), NULL, args, NULL);
    Call(Method(FindClass("UnityEngine.UI", "LayoutRebuilder"), "ForceRebuildLayoutImmediate", 1), NULL, args, NULL);
}

static BOOL UnboxInt32(Object *boxed, int32_t *outValue) {
    if (!boxed || unity.object_get_class(boxed) != FindClass("System", "Int32")) return NO;
    if (outValue) *outValue = *(const int32_t *)unity.object_unbox(boxed);
    return YES;
}

static BOOL UnboxFloat(Object *boxed, float *outValue) {
    if (!boxed || unity.object_get_class(boxed) != FindClass("System", "Single")) return NO;
    if (outValue) *outValue = *(const float *)unity.object_unbox(boxed);
    return YES;
}

static BOOL UnboxBool(Object *boxed) {
    return boxed && unity.object_get_class(boxed) == FindClass("System", "Boolean") &&
        *(const bool *)unity.object_unbox(boxed);
}

static BOOL ChildIgnoresLayout(Object *child) {
    if (!child) return NO;
    ClassInfo *leType = FindClass("UnityEngine.UI", "LayoutElement");
    ClassInfo *sysType = FindClass("System", "Type");
    ClassInfo *goType = FindClass("UnityEngine", "GameObject");
    ClassInfo *compType = FindClass("UnityEngine", "Component");
    if (!leType || !sysType) return NO;
    Object *typeObj = unity.type_get_object(unity.class_get_type(leType));
    if (!typeObj) return NO;
    Object *go = Get(child, "get_gameObject");
    const MethodInfo *getGoComp = (go && goType) ? Overload(goType, "GetComponent", 1, 0, sysType) : NULL;
    Object *le = getGoComp ? Call(getGoComp, go, (void *[]){typeObj}, NULL) : NULL;
    if (!le && compType) {
        const MethodInfo *getComp = Overload(compType, "GetComponent", 1, 0, sysType);
        if (getComp) le = Call(getComp, child, (void *[]){typeObj}, NULL);
    }
    return le ? UnboxBool(Get(le, "get_ignoreLayout")) : NO;
}

static NSString *ManagedObjectName(Object *obj) {
    if (!obj) return @"?";
    Object *str = Get(obj, "get_name");
    if (!str || unity.object_get_class(str) != FindClass("System", "String")) return @"?";
    static int32_t (*strLen)(Object *);
    static const uint16_t *(*strChars)(Object *);
    if (!strLen) strLen = (__typeof__(strLen))dlsym(RTLD_DEFAULT, "il2cpp_string_length");
    if (!strChars) strChars = (__typeof__(strChars))dlsym(RTLD_DEFAULT, "il2cpp_string_chars");
    if (!strLen || !strChars) return @"?";
    int32_t len = strLen(str);
    const uint16_t *chars = strChars(str);
    return (chars && len >= 0 && len <= 256)
        ? [[NSString alloc] initWithCharacters:chars length:(NSUInteger)len] : @"?";
}

static void ContentHorizontalPadding(Object *content, float *outLeft, float *outRight) {
    if (outLeft) *outLeft = 0;
    if (outRight) *outRight = 0;
    if (!content) return;
    ClassInfo *lgType = FindClass("UnityEngine.UI", "LayoutGroup");
    ClassInfo *sysType = FindClass("System", "Type");
    ClassInfo *goType = FindClass("UnityEngine", "GameObject");
    ClassInfo *compType = FindClass("UnityEngine", "Component");
    if (!lgType || !sysType) return;
    Object *typeObj = unity.type_get_object(unity.class_get_type(lgType));
    if (!typeObj) return;
    Object *go = Get(content, "get_gameObject");
    const MethodInfo *getGoComp = (go && goType) ? Overload(goType, "GetComponent", 1, 0, sysType) : NULL;
    Object *lg = getGoComp ? Call(getGoComp, go, (void *[]){typeObj}, NULL) : NULL;
    if (!lg && compType) {
        const MethodInfo *getComp = Overload(compType, "GetComponent", 1, 0, sysType);
        if (getComp) lg = Call(getComp, content, (void *[]){typeObj}, NULL);
    }
    Object *padding = lg ? Get(lg, "get_padding") : NULL;
    if (!padding) return;
    int32_t left = 0, right = 0;
    if (UnboxInt32(Get(padding, "get_left"), &left) && outLeft) *outLeft = (float)left;
    if (UnboxInt32(Get(padding, "get_right"), &right) && outRight) *outRight = (float)right;
}

static void MixSignature(NSUInteger *hash, NSUInteger value) {
    *hash = (*hash * 1315423911u) ^ (value + 0x9e3779b9u + (*hash << 6) + (*hash >> 2));
}

static void SetValue(Object *object, const char *name, void *value) {
    if (!object) return;
    void *args[] = {value};
    Call(Method(unity.object_get_class(object), name, 1), object, args, NULL);
}

static void Place(Object *rect, PreviewVector min, PreviewVector max, PreviewVector pivot,
                  PreviewVector size, PreviewVector position) {
    SetValue(rect, "set_anchorMin", &min);
    SetValue(rect, "set_anchorMax", &max);
    SetValue(rect, "set_pivot", &pivot);
    SetValue(rect, "set_sizeDelta", &size);
    SetValue(rect, "set_anchoredPosition", &position);
}

static void StretchAtTop(Object *rect, float top, float inset, float height) {
    Place(rect, (PreviewVector){0, 1}, (PreviewVector){1, 1}, (PreviewVector){.5f, 1},
        (PreviewVector){-2 * inset, height}, (PreviewVector){0, -top});
}

static void SetActive(Object *gameObject, bool active) {
    SetValue(gameObject, "SetActive", &active);
}

static void Destroy(Object *gameObject) {
    if (!gameObject) return;
    SetActive(gameObject, false);
    void *args[] = {gameObject};
    Call(Method(FindClass("UnityEngine", "Object"), "Destroy", 1), NULL, args, NULL);
}

static Object *NewChild(Object *parent, const char *name) {
    ClassInfo *type = FindClass("UnityEngine", "GameObject");
    ClassInfo *rect = FindClass("UnityEngine", "RectTransform");
    ClassInfo *systemType = FindClass("System", "Type");
    if (!parent || !type || !rect || !systemType) return NULL;
    static Object *(*makeArray)(ClassInfo *, uintptr_t);
    if (!makeArray) makeArray = (__typeof__(makeArray))dlsym(RTLD_DEFAULT, "il2cpp_array_new");
    if (!makeArray) return NULL;
    Object *components = makeArray(systemType, 1);
    if (!components) return NULL;
    const MethodInfo *setItem = Overload(FindClass("System", "Array"), "SetValue", 2, 1,
        FindClass("System", "Int32"));
    int32_t index = 0;
    void *setArgs[] = {unity.type_get_object(unity.class_get_type(rect)), &index};
    BOOL assigned = NO;
    Call(setItem, components, setArgs, &assigned);
    if (!assigned) return NULL;
    const MethodInfo *init = Overload(type, ".ctor", 2, 1, unity.object_get_class(components));
    Object *gameObject = init ? unity.object_new(type) : NULL;
    if (!gameObject) return NULL;
    void *initArgs[] = {unity.string_new(name), components};
    BOOL created = NO;
    Call(init, gameObject, initArgs, &created);
    if (!created) return NULL;
    Object *transform = Get(gameObject, "get_transform");
    const MethodInfo *attach = transform ? Method(unity.object_get_class(transform), "SetParent", 2) : NULL;
    bool worldPositionStays = false;
    void *parentArgs[] = {parent, &worldPositionStays};
    BOOL attached = NO;
    Call(attach, transform, parentArgs, &attached);
    if (!attached) { Destroy(gameObject); return NULL; }
    return gameObject;
}

static Object *AddComponent(Object *gameObject, ClassInfo *component) {
    if (!gameObject || !component) return NULL;
    const MethodInfo *add = Overload(unity.object_get_class(gameObject), "AddComponent", 1, 0,
        FindClass("System", "Type"));
    void *args[] = {unity.type_get_object(unity.class_get_type(component))};
    return args[0] ? Call(add, gameObject, args, NULL) : NULL;
}

static Object *NewImage(Object *gameObject, PreviewColor color, bool raycast) {
    Object *image = AddComponent(gameObject, FindClass("UnityEngine.UI", "Image"));
    SetValue(image, "set_color", &color);
    SetValue(image, "set_raycastTarget", &raycast);
    return image;
}

static Object *NewSwitchImage(Object *gameObject, Object *sprite, PreviewColor color) {
    Object *image = NewImage(gameObject, color, false);
    if (sprite) {
        int32_t sliced = 1;
        SetValue(image, "set_sprite", sprite);
        SetValue(image, "set_type", &sliced);
    }
    return image;
}

static Object *NewLabel(Object *gameObject, Object *fontSource, float size, const char *text, BOOL title) {
    Object *label = AddComponent(gameObject, FindClass("TMPro", "TextMeshProUGUI"));
    PreviewColor color = {.98f, .90f, .75f, 1};
    bool raycast = false;
    SetValue(label, "set_font", Get(fontSource, "get_font"));
    Object *material = Get(fontSource, "get_fontSharedMaterial");
    Object *sprites = Get(fontSource, "get_spriteAsset");
    Object *styles = Get(fontSource, "get_styleSheet");
    if (sprites) SetValue(label, "set_spriteAsset", sprites);
    if (styles) SetValue(label, "set_styleSheet", styles);
    if (material) SetValue(label, "set_fontSharedMaterial", material);
    int32_t alignment = title ? 513 : 257; // TextMeshPro Left and TopLeft
    int32_t fontStyle = 0;
    SetValue(label, "set_alignment", &alignment);
    SetValue(label, "set_fontStyle", &fontStyle);
    if (!title) {
        float paragraphSpacing = size * .32f;
        SetValue(label, "set_paragraphSpacing", &paragraphSpacing);
    }
    SetValue(label, "set_fontSize", &size);
    SetValue(label, "set_color", &color);
    SetValue(label, "set_raycastTarget", &raycast);
    SetValue(label, "set_text", unity.string_new(text));
    return label;
}

static Object *Target(GCHandle handle) {
    return handle ? unity.gchandle_get_target(handle) : NULL;
}

static BOOL ToggleOn(PreviewSwitch control) {
    Object *on = Get(Target(control.control), "get_isOn");
    return on && *(const bool *)unity.object_unbox(on);
}

@interface ItemPreviewView () {
    GCHandle _scroll;
    GCHandle _content;
    GCHandle _root;
    GCHandle _layout;
    GCHandle _upgradeLabel;
    GCHandle _enchantmentLabel;
    PreviewSwitch _upgrade;
    PreviewSwitch _enchant;
    float _fontSize;
    float _rowHeight;
    float _trackHeight;
    float _trackWidth;
    float _inset;
    float _gap;
    float _topPad;
    float _extraTop;
    float _drawnExtraTop;
    float _controlsHeight;
    float _width;
    NSUInteger _lastSiblingSignature;
    BOOL _drawnUpgrade;
    BOOL _drawnEnchant;
    BOOL _showEnchantFromTop;
    NSString *_upgradeText;
    NSString *_enchantmentText;
}
@property(nonatomic) NSMutableArray<NSNumber *> *handles;
@end

@implementation ItemPreviewView

- (GCHandle)retainObject:(Object *)object {
    if (!object) return 0;
    GCHandle handle = unity.gchandle_new(object, false);
    if (handle) [self.handles addObject:@(handle)];
    return handle;
}

- (PreviewSwitch)newSwitchNamed:(const char *)name at:(float)top fontSource:(Object *)fontSource sprite:(Object *)sprite {
    Object *row = NewChild(Get(Target(_root), "get_transform"), "Preview switch");
    Object *rect = Get(row, "get_transform");
    StretchAtTop(rect, top, _inset, _rowHeight);
    Object *hit = NewImage(row, (PreviewColor){0, 0, 0, 0}, true);
    Object *toggle = AddComponent(row, FindClass("UnityEngine.UI", "Toggle"));
    Object *title = NewChild(rect, "Switch label");
    Object *track = NewChild(rect, "Switch track");
    Object *trackRect = Get(track, "get_transform");
    Object *knob = NewChild(trackRect, "Switch thumb");
    if (!rect || !hit || !toggle || !title || !trackRect || !knob) return (PreviewSwitch){0};
    float labelSpace = _trackWidth + .8f * _fontSize;
    Place(Get(title, "get_transform"), (PreviewVector){0, 0}, (PreviewVector){1, 1},
        (PreviewVector){0, .5f}, (PreviewVector){-labelSpace, 0}, (PreviewVector){0, 0});
    NewLabel(title, fontSource, _fontSize, name, YES);
    Place(trackRect, (PreviewVector){1, .5f}, (PreviewVector){1, .5f}, (PreviewVector){1, .5f},
        (PreviewVector){_trackWidth, _trackHeight}, (PreviewVector){0, 0});
    Object *trackImage = NewSwitchImage(track, sprite, (PreviewColor){.30f, .23f, .16f, 1});
    NewSwitchImage(knob, sprite, (PreviewColor){.98f, .90f, .73f, 1});
    SetValue(toggle, "set_targetGraphic", hit);
    return (PreviewSwitch){[self retainObject:toggle], [self retainObject:trackImage],
        [self retainObject:Get(knob, "get_transform")]};
}

- (instancetype)initWithScroll:(Object *)scroll fontSource:(Object *)fontSource switchSprite:(Object *)sprite {
    if (!(self = [super init])) return nil;
    Object *content = Get(scroll, "get_content");
    Object *font = Get(fontSource, "get_font");
    Object *size = Get(fontSource, "get_fontSize");
    if (!content || !font || !size) return nil;
    float nativeSize = *(const float *)unity.object_unbox(size);
    if (!isfinite(nativeSize) || nativeSize <= 0) return nil;
    Object *bounds = Get(content, "get_rect");
    float width = bounds ? ((const float *)unity.object_unbox(bounds))[2] : 0;
    _fontSize = fmaxf(18, nativeSize * 1.18f);
    if (isfinite(width) && width >= 100) _fontSize = fminf(_fontSize, width * .09f);
    _rowHeight = _fontSize * 2.8f;
    _trackHeight = _fontSize * 1.75f;
    _trackWidth = _trackHeight * 1.75f;
    _inset = _fontSize * .65f;
    _gap = _fontSize * .35f;
    _topPad = 0;
    _extraTop = 0;
    _drawnExtraTop = -1;
    _controlsHeight = 2 * _rowHeight + 2 * _gap;
    self.handles = [NSMutableArray array];
    _scroll = [self retainObject:scroll];
    _content = [self retainObject:content];
    _root = [self retainObject:NewChild(content, "BPP Item Previews")];
    if (!_root) { [self remove]; return nil; }
    Object *root = Target(_root);
    _layout = [self retainObject:AddComponent(root, FindClass("UnityEngine.UI", "LayoutElement"))];
    Object *rect = Get(root, "get_transform");
    _upgrade = [self newSwitchNamed:"升级预览" at:_topPad fontSource:fontSource sprite:sprite];
    _enchant = [self newSwitchNamed:"附魔预览" at:_topPad + _rowHeight + _gap fontSource:fontSource sprite:sprite];
    _upgradeLabel = [self retainObject:NewLabel(NewChild(rect, "Upgrade effects"), fontSource, _fontSize, "", NO)];
    _enchantmentLabel = [self retainObject:NewLabel(NewChild(rect, "Enchantment effects"),
        fontSource, fminf(_fontSize, nativeSize * 1.05f), "", NO)];
    if (!_scroll || !_content || !_layout || !_upgrade.control || !_enchant.control || !_upgradeLabel || !_enchantmentLabel) {
        [self remove];
        return nil;
    }
    float flexible = 1;
    SetValue(Target(_layout), "set_flexibleWidth", &flexible);
    self.upgradeOn = NO;
    self.enchantOn = NO;
    return self;
}

- (BOOL)belongsTo:(Object *)content {
    return content && Target(_content) == content;
}

- (BOOL)hasLayout { return _width > 0; }

- (BOOL)upgradeOn { return ToggleOn(_upgrade); }
- (BOOL)enchantOn { return ToggleOn(_enchant); }
- (void)setUpgradeOn:(BOOL)on { bool value = on; SetValue(Target(_upgrade.control), "SetIsOnWithoutNotify", &value); }
- (void)setEnchantOn:(BOOL)on { bool value = on; SetValue(Target(_enchant.control), "SetIsOnWithoutNotify", &value); }

- (void)drawSwitch:(PreviewSwitch)control on:(BOOL)on top:(float)top {
    StretchAtTop(Get(Target(control.control), "get_transform"), top, _inset, _rowHeight);
    PreviewColor color = on ? (PreviewColor){.67f, .45f, .19f, 1} : (PreviewColor){.30f, .23f, .16f, 1};
    SetValue(Target(control.track), "set_color", &color);
    float side = on ? 1 : 0;
    float padding = _trackHeight * .11f;
    float size = _trackHeight - 2 * padding;
    Place(Target(control.knob), (PreviewVector){side, .5f}, (PreviewVector){side, .5f},
        (PreviewVector){side, .5f}, (PreviewVector){size, size}, (PreviewVector){on ? -padding : padding, 0});
}

- (float)layoutText:(NSString *)text label:(GCHandle)handle top:(float)top width:(float)width diag:(NSString **)outDiag {
    Object *label = Target(handle);
    SetActive(Get(label, "get_gameObject"), text.length > 0);
    if (!text.length) {
        if (outDiag) *outDiag = @"0(empty)";
        return 0;
    }
    Object *value = unity.string_new(text.UTF8String);
    SetValue(label, "set_text", value);
    ClassInfo *tmpBase = FindClass("TMPro", "TMP_Text");
    const MethodInfo *measure = Overload(tmpBase, "GetPreferredValues", 3, 0, FindClass("System", "String"));
    float unbounded = 100000;
    void *args[] = {value, &width, &unbounded};
    Object *result = Call(measure, label, args, NULL);
    float prefH = result ? ((const PreviewVector *)unity.object_unbox(result))->y : 0;

    Object *labelRect = Get(label, "get_rectTransform");
    Place(labelRect, (PreviewVector){0, 1}, (PreviewVector){0, 1}, (PreviewVector){0, 1},
        (PreviewVector){width, 10000.0f}, (PreviewVector){_inset, -top});

    const MethodInfo *forceBase = tmpBase ? Method(tmpBase, "ForceMeshUpdate", 2) : NULL;
    static const MethodInfo *(*getVirtualMethod)(Object *, const MethodInfo *);
    if (!getVirtualMethod) getVirtualMethod = (__typeof__(getVirtualMethod))dlsym(RTLD_DEFAULT, "il2cpp_object_get_virtual_method");
    const MethodInfo *forceImpl = (forceBase && getVirtualMethod) ? getVirtualMethod(label, forceBase) : NULL;
    if (!forceImpl) forceImpl = Method(unity.object_get_class(label), "ForceMeshUpdate", 2);
    BOOL fmuOk = NO;
    if (forceImpl) {
        bool ignoreActive = true, forceReparse = true;
        void *fArgs[] = {&ignoreActive, &forceReparse};
        Call(forceImpl, label, fArgs, &fmuOk);
    }
    if (!fmuOk) {
        const MethodInfo *force0Base = tmpBase ? Method(tmpBase, "ForceMeshUpdate", 0) : NULL;
        const MethodInfo *force0Impl = (force0Base && getVirtualMethod) ? getVirtualMethod(label, force0Base) : NULL;
        if (!force0Impl) force0Impl = Method(unity.object_get_class(label), "ForceMeshUpdate", 0);
        if (force0Impl) Call(force0Impl, label, NULL, &fmuOk);
    }

    float renderedH = 0, preferredH = 0, boundsReach = 0, boundsBox = 0;
    UnboxFloat(Get(label, "get_renderedHeight"), &renderedH);
    UnboxFloat(Get(label, "get_preferredHeight"), &preferredH);
    Object *tbObj = Get(label, "get_textBounds");
    ClassInfo *boundsType = FindClass("UnityEngine", "Bounds");
    if (tbObj && boundsType && unity.object_get_class(tbObj) == boundsType) {
        PreviewBounds b = *(const PreviewBounds *)unity.object_unbox(tbObj);
        if (isfinite(b.cy) && isfinite(b.ey)) {
            boundsReach = -(b.cy - b.ey);
            boundsBox = b.ey * 2.0f;
        }
    }

    float height = (isfinite(prefH) && prefH > 0 && prefH < 50000) ? prefH : _fontSize * 2;
    float candidates[] = {renderedH, preferredH, boundsReach, boundsBox};
    for (size_t i = 0; i < sizeof(candidates) / sizeof(candidates[0]); i++) {
        float c = candidates[i];
        if (isfinite(c) && c > 0 && c < 50000 && c > height) height = c;
    }
    height += _gap;
    StretchAtTop(labelRect, top, _inset, height);
    if (outDiag) {
        *outDiag = [NSString stringWithFormat:@"%.1f(fmu=%d,pref=%.1f,ren=%.1f,pH=%.1f,reach=%.1f,box=%.1f)",
            height, fmuOk, prefH, renderedH, preferredH, boundsReach, boundsBox];
    }
    return height;
}

- (NSString *)contentChildrenDiag:(Object *)content {
    int32_t count = 0;
    if (!UnboxInt32(Get(content, "get_childCount"), &count) || count <= 0) return @"";
    const MethodInfo *getChild = Method(unity.object_get_class(content), "GetChild", 1);
    if (!getChild) return @"";
    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithCapacity:(NSUInteger)count];
    for (int32_t i = 0; i < count; i++) {
        void *args[] = {&i};
        Object *child = Call(getChild, content, args, NULL);
        if (!child) continue;
        NSString *name = ManagedObjectName(Get(child, "get_gameObject"));
        BOOL active = UnboxBool(Get(Get(child, "get_gameObject"), "get_activeSelf"));
        BOOL ignore = ChildIgnoresLayout(child);
        Object *rObj = Get(child, "get_rect");
        Object *pObj = Get(child, "get_localPosition");
        Object *sObj = Get(child, "get_localScale");
        float yTop = 0, yBot = 0, h = 0;
        if (rObj) {
            const float *r = (const float *)unity.object_unbox(rObj);
            h = r[3];
            float py = pObj ? ((const float *)unity.object_unbox(pObj))[1] : 0;
            float sy = sObj ? ((const float *)unity.object_unbox(sObj))[1] : 1.0f;
            yTop = py + (r[1] + r[3]) * sy;
            yBot = py + r[1] * sy;
        }
        [lines addObject:[NSString stringWithFormat:@"c%d(%@) act=%d ign=%d top=%.1f bot=%.1f h=%.1f",
            i, name, active, ignore, yTop, yBot, h]];
    }
    return [lines componentsJoinedByString:@"\n"];
}

- (void)showUpgrade:(NSString *)upgrade enchantment:(NSString *)enchantment {
    Object *content = Target(_content), *root = Target(_root);
    if (!root || !content) return;
    Object *rect = Get(content, "get_rect");
    float contentW = rect ? ((const float *)unity.object_unbox(rect))[2] : 0;
    if (!isfinite(contentW) || contentW < 40) return;
    BOOL upgradeOn = self.upgradeOn, enchantOn = self.enchantOn;
    if (_width == contentW && _drawnExtraTop == _extraTop && _drawnUpgrade == upgradeOn && _drawnEnchant == enchantOn &&
        (_upgradeText == upgrade || [_upgradeText isEqual:upgrade]) &&
        (_enchantmentText == enchantment || [_enchantmentText isEqual:enchantment])) return;
    if (enchantOn != _drawnEnchant) _showEnchantFromTop = enchantOn;
    _width = contentW;
    _drawnExtraTop = _extraTop;
    _drawnUpgrade = upgradeOn;
    _drawnEnchant = enchantOn;
    _upgradeText = [upgrade copy];
    _enchantmentText = [enchantment copy];
    Object *rootTransform = Get(root, "get_transform");

    float padL = 0, padR = 0;
    ContentHorizontalPadding(content, &padL, &padR);
    float effectiveW = (padL + padR > 0 && contentW - padL - padR >= 40) ? (contentW - padL - padR) : contentW;
    NSString *upDiag = nil, *enDiag = nil;
    float height = 0, actualRootW = 0;
    for (int pass = 0; pass < 2; pass++) {
        StretchAtTop(rootTransform, 0, 0, 1000.0f);
        float textHeight = _topPad + _extraTop;
        float textWidth = fmaxf(1, effectiveW - 2 * _inset);
        textHeight += [self layoutText:upgrade label:_upgradeLabel top:textHeight width:textWidth diag:&upDiag];
        textHeight += [self layoutText:enchantment label:_enchantmentLabel top:textHeight width:textWidth diag:&enDiag];
        [self drawSwitch:_upgrade on:upgradeOn top:textHeight];
        [self drawSwitch:_enchant on:enchantOn top:textHeight + _rowHeight + _gap];
        height = textHeight + _controlsHeight;
        StretchAtTop(rootTransform, 0, 0, height);
        SetValue(Target(_layout), "set_minHeight", &height);
        SetValue(Target(_layout), "set_preferredHeight", &height);
        RebuildContentLayout(content);
        Object *rootRect = Get(rootTransform, "get_rect");
        actualRootW = rootRect ? ((const float *)unity.object_unbox(rootRect))[2] : 0;
        if (pass == 0 && isfinite(actualRootW) && actualRootW >= 40 && fabsf(actualRootW - effectiveW) > 1.0f) {
            effectiveW = actualRootW;
            continue;
        }
        break;
    }

    if (_showEnchantFromTop && enchantment.length) {
        _showEnchantFromTop = NO;
        Object *scroll = Target(_scroll);
        float top = 1;
        Get(scroll, "StopMovement");
        SetValue(scroll, "set_verticalNormalizedPosition", &top);
    }
    NSString *layoutDiag = [NSString stringWithFormat:
        @"%s\ncontentW=%.1f padL=%.1f padR=%.1f effW=%.1f actualRootW=%.1f font=%.1f topPad=%.1f extraTop=%.1f upLen=%lu enLen=%lu\n"
        "up=%@\nen=%@\nrootH=%.1f\n%@\n",
        BPP_BUILD_MARKER, contentW, padL, padR, effectiveW, actualRootW, _fontSize, _topPad, _extraTop,
        (unsigned long)upgrade.length, (unsigned long)enchantment.length,
        upDiag ?: @"", enDiag ?: @"", height, [self contentChildrenDiag:content]];
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    [layoutDiag writeToURL:[caches URLByAppendingPathComponent:@"BPPPreviewLayout.txt"]
        atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

- (NSUInteger)siblingSignatureForContent:(Object *)content rootTransform:(Object *)rootTransform overhang:(float *)outOverhang {
    if (outOverhang) *outOverhang = 0;
    int32_t count = 0;
    if (!UnboxInt32(Get(content, "get_childCount"), &count) || count <= 0) return 0;
    const MethodInfo *getChild = Method(unity.object_get_class(content), "GetChild", 1);
    if (!getChild) return 0;

    Object *rootRectObj = Get(rootTransform, "get_rect");
    Object *rootPosObj = Get(rootTransform, "get_localPosition");
    Object *rootScaleObj = Get(rootTransform, "get_localScale");
    float rootTop = 0, rootBottom = 0;
    BOOL hasRootBounds = rootRectObj && rootPosObj;
    if (hasRootBounds) {
        const float *rr = (const float *)unity.object_unbox(rootRectObj);
        const float *rp = (const float *)unity.object_unbox(rootPosObj);
        float sy = rootScaleObj ? ((const float *)unity.object_unbox(rootScaleObj))[1] : 1.0f;
        rootTop = rp[1] + (rr[1] + rr[3]) * sy;
        rootBottom = rp[1] + rr[1] * sy;
    }

    NSUInteger signature = (NSUInteger)count;
    float maxOverhang = 0;
    for (int32_t i = 0; i < count; i++) {
        void *args[] = {&i};
        Object *child = Call(getChild, content, args, NULL);
        if (!child) continue;
        if (child == rootTransform) {
            MixSignature(&signature, (NSUInteger)(i + 1));
            break;
        }
        BOOL active = UnboxBool(Get(Get(child, "get_gameObject"), "get_activeSelf"));
        MixSignature(&signature, active ? 1u : 0u);
        if (!active) continue;
        if (ChildIgnoresLayout(child)) {
            MixSignature(&signature, 0x101u);
            continue;
        }
        Object *rObj = Get(child, "get_rect");
        Object *pObj = Get(child, "get_localPosition");
        Object *aObj = Get(child, "get_anchoredPosition");
        Object *sObj = Get(child, "get_localScale");
        if (rObj) {
            const float *r = (const float *)unity.object_unbox(rObj);
            MixSignature(&signature, (NSUInteger)llroundf(r[3]));
            if (r[3] > 1.0f && pObj && hasRootBounds) {
                const float *p = (const float *)unity.object_unbox(pObj);
                float sy = sObj ? ((const float *)unity.object_unbox(sObj))[1] : 1.0f;
                float childTop = p[1] + (r[1] + r[3]) * sy;
                float childBottom = p[1] + r[1] * sy;
                if (childTop > rootTop + 1.0f && childBottom > rootBottom + 1.0f && childBottom < rootTop) {
                    float delta = rootTop - childBottom;
                    if (delta > maxOverhang) maxOverhang = delta;
                }
            }
        }
        if (aObj) {
            const PreviewVector *ap = (const PreviewVector *)unity.object_unbox(aObj);
            MixSignature(&signature, (NSUInteger)llroundf(ap->y));
        }
    }
    if (outOverhang) *outOverhang = maxOverhang;
    return signature;
}

- (void)syncLayoutWithContent {
    Object *content = Target(_content), *root = Target(_root);
    if (!content || !root) return;
    Object *rootTransform = Get(root, "get_transform");
    if (!rootTransform) return;

    int32_t count = 0;
    BOOL moved = NO;
    if (UnboxInt32(Get(content, "get_childCount"), &count) && count > 0) {
        const MethodInfo *getChild = Method(unity.object_get_class(content), "GetChild", 1);
        int32_t lastIndex = count - 1;
        void *args[] = {&lastIndex};
        Object *lastChild = getChild ? Call(getChild, content, args, NULL) : NULL;
        if (lastChild && lastChild != rootTransform) {
            Get(rootTransform, "SetAsLastSibling");
            moved = YES;
        }
    }

    float overhang = 0;
    NSUInteger signature = [self siblingSignatureForContent:content rootTransform:rootTransform overhang:&overhang];
    if (moved || signature != _lastSiblingSignature) {
        RebuildContentLayout(content);
        signature = [self siblingSignatureForContent:content rootTransform:rootTransform overhang:&overhang];
        float desiredExtra = overhang > 1.0f ? fminf(40.0f, ceilf(overhang)) : 0.0f;
        if (fabsf(desiredExtra - _extraTop) > 1.0f) {
            _extraTop = desiredExtra;
            [self showUpgrade:_upgradeText enchantment:_enchantmentText];
            signature = [self siblingSignatureForContent:content rootTransform:rootTransform overhang:NULL];
        }
        _lastSiblingSignature = signature;
    }
}

- (void)invalidateLayout {
    _lastSiblingSignature = 0;
    _width = 0;
}

- (void)remove {
    Object *content = Target(_content);
    Destroy(Target(_root));
    if (content) {
        void *args[] = {content};
        Call(Method(FindClass("UnityEngine.UI", "LayoutRebuilder"), "ForceRebuildLayoutImmediate", 1), NULL, args, NULL);
    }
    for (NSNumber *handle in self.handles) unity.gchandle_free(handle.unsignedLongLongValue);
    [self.handles removeAllObjects];
    _scroll = 0;
    _content = 0;
    _root = 0;
}
@end
