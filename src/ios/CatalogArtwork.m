#import "CatalogArtwork.h"
#include <dlfcn.h>
#include <math.h>
#include <stdbool.h>

typedef struct Il2CppObject Object;
typedef struct Il2CppClass ClassInfo;
typedef struct Il2CppImage Image;
typedef struct Il2CppAssembly Assembly;
typedef struct Il2CppDomain Domain;
typedef struct Il2CppType Type;
typedef struct Il2CppException Exception;
typedef struct MethodInfo MethodInfo;
typedef struct FieldInfo FieldInfo;
typedef uintptr_t GCHandle;

#define UNITY_API(X) \
    X(domain_get, Domain *, (void)) \
    X(domain_get_assemblies, const Assembly **, (const Domain *, size_t *)) \
    X(assembly_get_image, const Image *, (const Assembly *)) \
    X(class_from_name, ClassInfo *, (const Image *, const char *, const char *)) \
    X(class_get_type, const Type *, (ClassInfo *)) \
    X(class_from_type, ClassInfo *, (const Type *)) \
    X(class_is_assignable_from, bool, (ClassInfo *, ClassInfo *)) \
    X(class_get_field_from_name, FieldInfo *, (ClassInfo *, const char *)) \
    X(class_get_method_from_name, const MethodInfo *, (ClassInfo *, const char *, int)) \
    X(class_get_methods, const MethodInfo *, (ClassInfo *, void **)) \
    X(method_get_name, const char *, (const MethodInfo *)) \
    X(method_get_param_count, uint32_t, (const MethodInfo *)) \
    X(method_get_param, const Type *, (const MethodInfo *, uint32_t)) \
    X(type_get_object, Object *, (const Type *)) \
    X(field_get_value_object, Object *, (FieldInfo *, Object *)) \
    X(runtime_invoke, Object *, (const MethodInfo *, void *, void **, Exception **)) \
    X(object_get_class, ClassInfo *, (Object *)) \
    X(object_new, Object *, (ClassInfo *)) \
    X(object_unbox, void *, (Object *)) \
    X(string_new, Object *, (const char *)) \
    X(array_length, uint32_t, (Object *)) \
    X(array_object_header_size, uint32_t, (void)) \
    X(gchandle_new, GCHandle, (Object *, bool)) \
    X(gchandle_get_target, Object *, (GCHandle)) \
    X(gchandle_free, void, (GCHandle)) \
    X(thread_current, void *, (void))

#define MEMBER(name, result, args) result (*name) args;
static struct { UNITY_API(MEMBER) } unity;
#undef MEMBER

static BOOL BindUnity(void) {
#define BIND(name, result, args) \
    if (!unity.name) unity.name = (__typeof__(unity.name))dlsym(RTLD_DEFAULT, "il2cpp_" #name); \
    if (!unity.name) return NO;
    UNITY_API(BIND)
#undef BIND
    return unity.domain_get() && unity.thread_current();
}

static ClassInfo *FindClass(const char *space, const char *name) {
    static NSMutableDictionary<NSString *, NSValue *> *classes;
    if (!classes) classes = [NSMutableDictionary dictionary];
    NSString *key = [NSString stringWithFormat:@"%s.%s", space, name];
    ClassInfo *existing = [classes[key] pointerValue];
    if (existing) return existing;
    size_t count = 0;
    const Assembly **assemblies = unity.domain_get_assemblies(unity.domain_get(), &count);
    for (size_t i = 0; assemblies && i < count; i++) {
        ClassInfo *klass = unity.class_from_name(unity.assembly_get_image(assemblies[i]), space, name);
        if (klass) {
            classes[key] = [NSValue valueWithPointer:klass];
            return klass;
        }
    }
    return NULL;
}

static const MethodInfo *Method(ClassInfo *klass, const char *name, int count) {
    return klass ? unity.class_get_method_from_name(klass, name, count) : NULL;
}

static const MethodInfo *Overload(ClassInfo *owner, const char *name, int count, unsigned index, ClassInfo *parameter) {
    if (!owner || !parameter) return NULL;
    void *iter = NULL;
    const MethodInfo *method;
    while ((method = unity.class_get_methods(owner, &iter))) {
        if (unity.method_get_param_count(method) == (uint32_t)count &&
            strcmp(unity.method_get_name(method), name) == 0 &&
            unity.class_from_type(unity.method_get_param(method, index)) == parameter) return method;
    }
    return NULL;
}

static Object *Call(const MethodInfo *method, void *object, void **args, BOOL *succeeded) {
    Exception *exception = NULL;
    Object *value = method ? unity.runtime_invoke(method, object, args, &exception) : NULL;
    if (succeeded) *succeeded = method && !exception;
    return exception ? NULL : value;
}

static Object *Get(Object *object, const char *getter) {
    return object ? Call(Method(unity.object_get_class(object), getter, 0), object, NULL, NULL) : NULL;
}

static Object *HandleCall(Object *handle, const char *method) {
    return handle ? Call(Method(unity.object_get_class(handle), method, 0),
                         unity.object_unbox(handle), NULL, NULL) : NULL;
}

static BOOL BoxedBool(Object *value) {
    return value && *(const bool *)unity.object_unbox(value);
}

static int Integer(Object *value) {
    return value ? *(const int32_t *)unity.object_unbox(value) : 0;
}

static BOOL IsKind(Object *object, ClassInfo *klass) {
    return object && klass && unity.class_is_assignable_from(klass, unity.object_get_class(object));
}

typedef struct { float x, y, width, height; } ArtRect;
typedef struct { float x, y; } ArtVector;

static NSData *EncodeTexture(Object *asset, BOOL skill) {
    ClassInfo *textureClass = FindClass("UnityEngine", "Texture");
    ClassInfo *spriteClass = FindClass("UnityEngine", "Sprite");
    BOOL sprite = IsKind(asset, spriteClass);
    Object *texture = sprite ? Get(asset, "get_texture") : asset;
    if (!IsKind(texture, textureClass)) return nil;
    int sourceWidth = Integer(Get(texture, "get_width"));
    int sourceHeight = Integer(Get(texture, "get_height"));
    if (sourceWidth <= 0 || sourceHeight <= 0) return nil;
    ArtRect crop = {0, 0, (float)sourceWidth, (float)sourceHeight};
    if (sprite) {
        Object *rect = Get(asset, "get_textureRect");
        if (!rect) return nil;
        memcpy(&crop, unity.object_unbox(rect), sizeof(crop));
        if (!isfinite(crop.x) || !isfinite(crop.y) || !isfinite(crop.width) || !isfinite(crop.height) ||
            crop.x < 0 || crop.y < 0 || crop.width <= 0 || crop.height <= 0 ||
            crop.x + crop.width > sourceWidth || crop.y + crop.height > sourceHeight) return nil;
    }

    ClassInfo *renderTexture = FindClass("UnityEngine", "RenderTexture");
    ClassInfo *texture2D = FindClass("UnityEngine", "Texture2D");
    ClassInfo *object = FindClass("UnityEngine", "Object");
    ClassInfo *graphics = FindClass("UnityEngine", "Graphics");
    ClassInfo *imageConversion = FindClass("UnityEngine", "ImageConversion");
    const MethodInfo *getActive = Method(renderTexture, "get_active", 0);
    const MethodInfo *setActive = Method(renderTexture, "set_active", 1);
    const MethodInfo *release = Method(renderTexture, "ReleaseTemporary", 1);
    const MethodInfo *allocate = Method(renderTexture, "GetTemporary", 3);
    const MethodInfo *constructor = Overload(texture2D, ".ctor", 4, 2, FindClass("UnityEngine", "TextureFormat"));
    const MethodInfo *blit = sprite
        ? Overload(graphics, "Blit", 4, 2, FindClass("UnityEngine", "Vector2")) : Overload(graphics, "Blit", 2, 1, renderTexture);
    if (sprite && blit && unity.class_from_type(unity.method_get_param(blit, 1)) != renderTexture) {
        // Newer engine versions also have a GraphicsTexture overload with Vector2 coordinates.
        void *iter = NULL;
        while ((blit = unity.class_get_methods(graphics, &iter))) {
            if (unity.method_get_param_count(blit) == 4 && strcmp(unity.method_get_name(blit), "Blit") == 0 &&
                unity.class_from_type(unity.method_get_param(blit, 1)) == renderTexture &&
                unity.class_from_type(unity.method_get_param(blit, 2)) == FindClass("UnityEngine", "Vector2")) break;
        }
    }
    const MethodInfo *readPixels = Method(texture2D, "ReadPixels", 4);
    const MethodInfo *encode = Method(imageConversion, "EncodeToPNG", 1);
    const MethodInfo *destroy = Method(object, "Destroy", 1);
    if (!getActive || !setActive || !release || !allocate || !constructor || !blit || !readPixels || !encode || !destroy)
        return nil;

    float scale = fminf(1, 480.0f / fmaxf(crop.width, crop.height));
    int width = MAX(1, (int)roundf(crop.width * scale));
    int height = MAX(1, (int)roundf(crop.height * scale));
    int zero = 0;
    int format = skill ? 4 : 3; // TextureFormat.RGBA32 / RGB24
    bool mipmaps = false;
    BOOL ok = NO;
    Object *previous = Call(getActive, NULL, NULL, &ok);
    if (!ok) return nil;
    Object *target = Call(allocate, NULL, (void *[]){ &width, &height, &zero }, NULL);
    if (!target) return nil;
    Object *readable = NULL;
    NSData *image = nil;
    @try {
        ArtVector uvScale = {crop.width / sourceWidth, crop.height / sourceHeight};
        ArtVector uvOffset = {crop.x / sourceWidth, crop.y / sourceHeight};
        Call(blit, NULL, (void *[]){ texture, target, &uvScale, &uvOffset }, &ok);
        if (!ok) return nil;
        Call(setActive, NULL, (void *[]){ target }, &ok);
        if (!ok) return nil;
        readable = unity.object_new(texture2D);
        if (!readable) return nil;
        Call(constructor, readable, (void *[]){ &width, &height, &format, &mipmaps }, &ok);
        if (!ok) return nil;
        ArtRect rect = {0, 0, (float)width, (float)height};
        Call(readPixels, readable, (void *[]){ &rect, &zero, &zero, &mipmaps }, &ok);
        if (!ok) return nil;
        Object *encoded = Call(encode, NULL, (void *[]){ readable }, NULL);
        uint32_t length = encoded ? unity.array_length(encoded) : 0;
        if (length && length <= 4 * 1024 * 1024) {
            const uint8_t *bytes = (const uint8_t *)encoded + unity.array_object_header_size();
            image = [NSData dataWithBytes:bytes length:length];
        }
    } @finally {
        Call(setActive, NULL, (void *[]){ previous }, NULL);
        Call(release, NULL, (void *[]){ target }, NULL);
        if (readable) Call(destroy, NULL, (void *[]){ readable }, NULL);
    }
    return image;
}

typedef void (^ArtCompletion)(NSData *image);

@interface CatalogArtRequest : NSObject
@property(nonatomic, copy) NSString *key;
@property(nonatomic, copy) NSString *cacheKey;
@property(nonatomic) BOOL skill;
@property(nonatomic) NSTimeInterval deadline;
@property(nonatomic) NSMutableArray<ArtCompletion> *callbacks;
- (void)run:(ArtCompletion)completion;
@end

@implementation CatalogArtRequest {
    ClassInfo *_addressables;
    ClassInfo *_desiredType;
    GCHandle _handles[5];
    NSUInteger _handleCount;
}

- (Object *)pin:(Object *)value {
    if (!value || _handleCount == sizeof(_handles) / sizeof(_handles[0])) return NULL;
    GCHandle handle = unity.gchandle_new(value, false);
    if (!handle) {
        HandleCall(value, "Release");
        return NULL;
    }
    _handles[_handleCount++] = handle;
    return value;
}

- (void)finish:(ArtCompletion)completion image:(NSData *)image {
    while (_handleCount) {
        GCHandle handle = _handles[--_handleCount];
        HandleCall(unity.gchandle_get_target(handle), "Release");
        unity.gchandle_free(handle);
    }
    completion(image);
}

- (Object *)locate:(Object *)key type:(ClassInfo *)type {
    if (!key || !type) return NULL;
    _desiredType = type;
    Object *managedType = unity.type_get_object(unity.class_get_type(type));
    return managedType ? [self pin:Call(Method(_addressables, "LoadResourceLocationsAsync", 2), NULL,
                                      (void *[]){ key, managedType }, NULL)] : NULL;
}

- (void)run:(ArtCompletion)completion {
    if (!BindUnity() || NSProcessInfo.processInfo.systemUptime >= self.deadline) {
        completion(nil);
        return;
    }
    Object *instance = Call(Method(FindClass("TheBazaar", "GameInstance"), "get_Instance", 0), NULL, NULL, NULL);
    if (!BoxedBool(Get(instance, "get_IsInitialized"))) {
        completion(nil);
        return;
    }
    _addressables = FindClass("UnityEngine.AddressableAssets", "Addressables");
    ClassInfo *type = self.skill ? FindClass("UnityEngine", "Texture2D")
        : FindClass("TheBazaar.Assets.Scripts.ScriptableObjectsScripts", "CardAssetDataSO");
    Object *handle = [self locate:unity.string_new(self.key.UTF8String) type:type];
    if (!handle) {
        [self finish:completion image:nil];
        return;
    }
    [self pollLocation:YES material:NO sprite:NO completion:completion];
}

- (void)pollLocation:(BOOL)location material:(BOOL)material sprite:(BOOL)sprite completion:(ArtCompletion)completion {
    Object *handle = unity.gchandle_get_target(_handles[_handleCount - 1]);
    if (NSProcessInfo.processInfo.systemUptime >= self.deadline || !BoxedBool(HandleCall(handle, "IsValid"))) {
        [self finish:completion image:nil];
        return;
    }
    if (!BoxedBool(HandleCall(handle, "get_IsDone"))) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            [self pollLocation:location material:material sprite:sprite completion:completion];
        });
        return;
    }
    Object *result = Integer(HandleCall(handle, "get_Status")) == 1 ? HandleCall(handle, "get_Result") : NULL;
    if (location && [self beginAsset:result]) {
        [self pollLocation:NO material:material sprite:sprite completion:completion];
        return;
    }
    if (!location && IsKind(result, _desiredType)) {
        if (self.skill || material) {
            Object *texture = result;
            if (material) {
                const MethodInfo *getTexture = Overload(unity.object_get_class(result), "GetTexture", 1, 0,
                                                        FindClass("System", "String"));
                texture = Call(getTexture, result, (void *[]){ unity.string_new("_MainTex") }, NULL);
                if (!texture) texture = Get(result, "get_mainTexture");
            }
            [self finish:completion image:EncodeTexture(texture, self.skill)];
            return;
        }
        FieldInfo *field = unity.class_get_field_from_name(unity.object_get_class(result), "cardMaterialReference");
        Object *reference = field ? unity.field_get_value_object(field, result) : NULL;
        Object *guid = Get(reference, "get_AssetGUID");
        if ([self locate:guid type:FindClass("UnityEngine", "Material")]) {
            [self pollLocation:YES material:YES sprite:NO completion:completion];
            return;
        }
    }
    if (self.skill && !sprite &&
        [self locate:unity.string_new(self.key.UTF8String) type:FindClass("UnityEngine", "Sprite")]) {
        [self pollLocation:YES material:NO sprite:YES completion:completion];
        return;
    }
    [self finish:completion image:nil];
}

- (BOOL)beginAsset:(Object *)locations {
    if (!locations || Integer(Get(locations, "get_Count")) < 1) return NO;
    int index = 0;
    Object *location = Call(Method(unity.object_get_class(locations), "get_Item", 1), locations,
                            (void *[]){ &index }, NULL);
    Object *manager = Call(Method(_addressables, "get_ResourceManager", 0), NULL, NULL, NULL);
    if (!location || !manager) return NO;
    bool releaseOnFailure = false;
    Object *type = unity.type_get_object(unity.class_get_type(_desiredType));
    return type && [self pin:Call(Method(unity.object_get_class(manager), "ProvideResource", 3), manager,
                                  (void *[]){ location, type, &releaseOnFailure }, NULL)] != NULL;
}
@end

@implementation CatalogArtwork {
    NSCache<NSString *, NSData *> *_images;
    NSMutableDictionary<NSString *, CatalogArtRequest *> *_pending;
    NSMutableArray<CatalogArtRequest *> *_queue;
    NSUInteger _running;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _images = [NSCache new];
        _images.totalCostLimit = 24 * 1024 * 1024;
        _pending = [NSMutableDictionary dictionary];
        _queue = [NSMutableArray array];
    }
    return self;
}

- (NSData *)imageForKey:(NSString *)artKey skill:(BOOL)skill revision:(NSString *)revision {
    if (NSThread.isMainThread) return nil;
    NSString *key = [NSString stringWithFormat:@"%@/%d/%@", revision, skill, artKey];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSData *result = nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        result = [self->_images objectForKey:key];
        if (result) {
            dispatch_semaphore_signal(done);
            return;
        }
        CatalogArtRequest *request = self->_pending[key];
        if (!request) {
            request = [CatalogArtRequest new];
            request.key = artKey;
            request.cacheKey = key;
            request.skill = skill;
            request.deadline = NSProcessInfo.processInfo.systemUptime + 9;
            request.callbacks = [NSMutableArray array];
            self->_pending[key] = request;
            [self->_queue addObject:request];
        }
        [request.callbacks addObject:^(NSData *image) {
            result = image;
            dispatch_semaphore_signal(done);
        }];
        [self pump];
    });
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 11 * NSEC_PER_SEC))) return nil;
    return result;
}

- (void)pump {
    while (_running < 2 && _queue.count) {
        CatalogArtRequest *request = _queue.firstObject;
        [_queue removeObjectAtIndex:0];
        _running++;
        [request run:^(NSData *image) {
            if (image) [self->_images setObject:image forKey:request.cacheKey cost:image.length];
            [self->_pending removeObjectForKey:request.cacheKey];
            for (ArtCompletion callback in request.callbacks) callback(image);
            self->_running--;
            dispatch_async(dispatch_get_main_queue(), ^{ [self pump]; });
        }];
    }
}
@end
