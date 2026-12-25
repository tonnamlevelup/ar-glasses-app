// อุดช่องโหว่ของการ์ดจอจำลองบน Mac Intel ที่ตอบขนาดหน่วยความจำเป็นศูนย์ ใช้เฉพาะตอนตรวจ
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#import <objc/message.h>

@interface FakeHeap : NSObject <MTLHeap> { id<MTLDevice> dev; MTLHeapDescriptor *d; } @end
@implementation FakeHeap
@synthesize label;
- (instancetype)initWith:(id<MTLDevice>)v d:(MTLHeapDescriptor *)x { self = [super init]; dev = v; d = [x copy]; return self; }
- (id<MTLDevice>)device { return dev; }
- (MTLStorageMode)storageMode { return d.storageMode; }
- (MTLCPUCacheMode)cpuCacheMode { return d.cpuCacheMode; }
- (MTLHazardTrackingMode)hazardTrackingMode { return MTLHazardTrackingModeTracked; }
- (MTLResourceOptions)resourceOptions { return (d.cpuCacheMode << MTLResourceCPUCacheModeShift) | (d.storageMode << MTLResourceStorageModeShift); }
- (MTLHeapType)type { return d.type; }
- (NSUInteger)size { return d.size; }
- (NSUInteger)usedSize { return 0; }
- (NSUInteger)currentAllocatedSize { return d.size; }
- (NSUInteger)allocatedSize { return d.size; }
- (NSUInteger)maxAvailableSizeWithAlignment:(NSUInteger)a { return d.size; }
- (id<MTLBuffer>)newBufferWithLength:(NSUInteger)l options:(MTLResourceOptions)o { return [dev newBufferWithLength:l options:(o & ~(MTLResourceOptions)MTLResourceHazardTrackingModeMask)]; }
- (id<MTLTexture>)newTextureWithDescriptor:(MTLTextureDescriptor *)t { MTLTextureDescriptor *c = [t copy]; c.hazardTrackingMode = MTLHazardTrackingModeDefault; return [dev newTextureWithDescriptor:c]; }
- (id<MTLBuffer>)newBufferWithLength:(NSUInteger)l options:(MTLResourceOptions)o offset:(NSUInteger)f { return [self newBufferWithLength:l options:o]; }
- (id<MTLTexture>)newTextureWithDescriptor:(MTLTextureDescriptor *)t offset:(NSUInteger)f { return [self newTextureWithDescriptor:t]; }
- (id<MTLAccelerationStructure>)newAccelerationStructureWithSize:(NSUInteger)s { return nil; }
- (id<MTLAccelerationStructure>)newAccelerationStructureWithDescriptor:(MTLAccelerationStructureDescriptor *)s { return nil; }
- (id<MTLAccelerationStructure>)newAccelerationStructureWithSize:(NSUInteger)s offset:(NSUInteger)f { return nil; }
- (id<MTLAccelerationStructure>)newAccelerationStructureWithDescriptor:(MTLAccelerationStructureDescriptor *)s offset:(NSUInteger)f { return nil; }
- (MTLPurgeableState)setPurgeableState:(MTLPurgeableState)s { return MTLPurgeableStateNonVolatile; }
@end

static NSUInteger up(NSUInteger v) { NSUInteger a = 65536; return MAX(a, (v + a - 1) & ~(a - 1)); }
static MTLSizeAndAlign texSize(id self, SEL _cmd, MTLTextureDescriptor *t) {
    NSUInteger n = MAX(t.width, 1) * MAX(t.height, 1) * MAX(t.depth, 1) * MAX(t.arrayLength, 1) * MAX(t.sampleCount, 1) * 8 * (t.textureType == MTLTextureTypeCube || t.textureType == MTLTextureTypeCubeArray ? 6 : 1);
    MTLSizeAndAlign r = { up(n + n / 3), 65536 }; return r;
}
static MTLSizeAndAlign bufSize(id self, SEL _cmd, NSUInteger l, MTLResourceOptions o) { MTLSizeAndAlign r = { up(l), 65536 }; return r; }
static id heap(id self, SEL _cmd, MTLHeapDescriptor *d) __attribute__((ns_returns_retained)); // ชื่อขึ้นต้นด้วย new ผู้เรียกถือว่าได้ความเป็นเจ้าของ
static id heap(id self, SEL _cmd, MTLHeapDescriptor *d) { return [[FakeHeap alloc] initWith:self d:d]; }
static void nothing1(id self, SEL _cmd, id h) {}
static void nothing2(id self, SEL _cmd, id h, NSUInteger s) {}
static void nothing3(id self, SEL _cmd, const id *h, NSUInteger n) {}
static void nothing4(id self, SEL _cmd, const id *h, NSUInteger n, NSUInteger s) {}
static void swap(Class c, SEL s, IMP i) { Method m = class_getInstanceMethod(c, s); if (m) class_replaceMethod(c, s, i, method_getTypeEncoding(m)); }

__attribute__((constructor)) static void patch(void) {
    @autoreleasepool {
        id<MTLDevice> d = MTLCreateSystemDefaultDevice(); if (!d) return;
        MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:256 height:256 mipmapped:NO]; t.storageMode = MTLStorageModePrivate;
        MTLSizeAndAlign a = [d heapTextureSizeAndAlignWithDescriptor:t], b = [d heapBufferSizeAndAlignWithLength:4096 options:MTLResourceStorageModePrivate];
        MTLHeapDescriptor *h = [MTLHeapDescriptor new]; h.size = 1 << 20; h.storageMode = MTLStorageModePrivate; id<MTLHeap> real = a.align ? [d newHeapWithDescriptor:h] : nil;
        printf("PROBE การ์ดจอ %s ช่องภาพ %lu/%lu ช่องข้อมูล %lu/%lu heap %s\n", d.name.UTF8String, (unsigned long)a.size, (unsigned long)a.align, (unsigned long)b.size, (unsigned long)b.align, real ? "ได้" : "ไม่ได้"); fflush(stdout);
        if (a.align) return;
        Class c = object_getClass(d);
        swap(c, @selector(heapTextureSizeAndAlignWithDescriptor:), (IMP)texSize); swap(c, @selector(heapBufferSizeAndAlignWithLength:options:), (IMP)bufSize); swap(c, @selector(newHeapWithDescriptor:), (IMP)heap);
        // ตัวส่งงานของการ์ดจอไม่รู้จัก heap ปลอม
        unsigned n = 0; Class *all = objc_copyClassList(&n);
        for (unsigned i = 0; i < n; i++) {
            const char *name = class_getName(all[i]); if (!strstr(name, "Encoder")) continue;
            if (class_getInstanceMethod(all[i], @selector(useHeap:))) swap(all[i], @selector(useHeap:), (IMP)nothing1);
            if (class_getInstanceMethod(all[i], @selector(useHeap:stages:))) swap(all[i], @selector(useHeap:stages:), (IMP)nothing2);
            if (class_getInstanceMethod(all[i], @selector(useHeaps:count:))) swap(all[i], @selector(useHeaps:count:), (IMP)nothing3);
            if (class_getInstanceMethod(all[i], @selector(useHeaps:count:stages:))) swap(all[i], @selector(useHeaps:count:stages:), (IMP)nothing4);
        }
        free(all); printf("PROBE อุดช่องหน่วยความจำของการ์ดจอจำลองแล้ว\n"); fflush(stdout);
    }
}
