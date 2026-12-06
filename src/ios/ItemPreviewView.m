#import "ItemPreviewView.h"
#include <dlfcn.h>
#include <math.h>

typedef struct { float x, y; } PreviewVector;
typedef struct { float r, g, b, a; } PreviewColor;

typedef struct {
    GCHandle control;
    GCHandle track;
    GCHandle knob;
} PreviewSwitch;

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
    float _controlsHeight;
    float _width;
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
    _controlsHeight = 2 * _rowHeight + 3 * _gap;
    self.handles = [NSMutableArray array];
    _scroll = [self retainObject:scroll];
    _content = [self retainObject:content];
    _root = [self retainObject:NewChild(content, "BPP Item Previews")];
    if (!_root) { [self remove]; return nil; }
    Object *root = Target(_root);
    _layout = [self retainObject:AddComponent(root, FindClass("UnityEngine.UI", "LayoutElement"))];
    Object *rect = Get(root, "get_transform");
    Object *divider = NewChild(rect, "Preview separator");
    StretchAtTop(Get(divider, "get_transform"), 0, _inset, 2);
    NewImage(divider, (PreviewColor){.63f, .42f, .23f, .50f}, false);
    _upgrade = [self newSwitchNamed:"升级预览" at:_gap fontSource:fontSource sprite:sprite];
    _enchant = [self newSwitchNamed:"附魔预览" at:_rowHeight + 2 * _gap fontSource:fontSource sprite:sprite];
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

- (float)layoutText:(NSString *)text label:(GCHandle)handle top:(float)top width:(float)width {
    Object *label = Target(handle);
    SetActive(Get(label, "get_gameObject"), text.length > 0);
    if (!text.length) return 0;
    Object *value = unity.string_new(text.UTF8String);
    SetValue(label, "set_text", value);
    const MethodInfo *measure = Overload(FindClass("TMPro", "TMP_Text"), "GetPreferredValues", 3, 0,
        FindClass("System", "String"));
    float unbounded = 100000;
    void *args[] = {value, &width, &unbounded};
    Object *result = Call(measure, label, args, NULL);
    float height = result ? ((const PreviewVector *)unity.object_unbox(result))->y : _fontSize * 2;
    if (!isfinite(height) || height <= 0) height = _fontSize * 2;
    height += _gap;
    StretchAtTop(Get(label, "get_rectTransform"), top, _inset, height);
    return height;
}

- (void)showUpgrade:(NSString *)upgrade enchantment:(NSString *)enchantment {
    Object *content = Target(_content), *root = Target(_root);
    if (!root || !content) return;
    Object *rect = Get(content, "get_rect");
    float width = rect ? ((const float *)unity.object_unbox(rect))[2] : 0;
    if (!isfinite(width) || width < 40) return;
    BOOL upgradeOn = self.upgradeOn, enchantOn = self.enchantOn;
    if (_width == width && _drawnUpgrade == upgradeOn && _drawnEnchant == enchantOn &&
        (_upgradeText == upgrade || [_upgradeText isEqual:upgrade]) &&
        (_enchantmentText == enchantment || [_enchantmentText isEqual:enchantment])) return;
    if (enchantOn != _drawnEnchant) _showEnchantFromTop = enchantOn;
    _width = width;
    _drawnUpgrade = upgradeOn;
    _drawnEnchant = enchantOn;
    _upgradeText = [upgrade copy];
    _enchantmentText = [enchantment copy];
    float textHeight = upgrade.length || enchantment.length ? _gap : 0;
    float textWidth = fmaxf(1, width - 2 * _inset);
    textHeight += [self layoutText:upgrade label:_upgradeLabel top:textHeight width:textWidth];
    textHeight += [self layoutText:enchantment label:_enchantmentLabel top:textHeight width:textWidth];
    [self drawSwitch:_upgrade on:upgradeOn top:textHeight + _gap];
    [self drawSwitch:_enchant on:enchantOn top:textHeight + _rowHeight + 2 * _gap];
    float height = textHeight + _controlsHeight;
    StretchAtTop(Get(root, "get_transform"), 0, 0, height);
    SetValue(Target(_layout), "set_minHeight", &height);
    SetValue(Target(_layout), "set_preferredHeight", &height);
    void *args[] = {content};
    Call(Method(FindClass("UnityEngine.UI", "LayoutRebuilder"), "ForceRebuildLayoutImmediate", 1), NULL, args, NULL);
    if (_showEnchantFromTop && enchantment.length) {
        _showEnchantFromTop = NO;
        Object *scroll = Target(_scroll);
        float top = 1;
        Get(scroll, "StopMovement");
        SetValue(scroll, "set_verticalNormalizedPosition", &top);
    }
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
