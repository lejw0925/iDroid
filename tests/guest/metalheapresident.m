// SPDX-License-Identifier: GPL-3.0-or-later

// The resident sibling of a texture in a Shared heap: a render target A at offset 0, and a buffer
// B at a nonzero offset reached by a compute kernel only through a texture-buffer view named by an
// argument buffer, while a committed residency set holds the heap. This is the case where a
// command buffer's declared uses name A alone, and B's changed bytes must still reach the GPU and
// its writes come back to the CPU.
//   metalheapresident
// The test makes an 8 MiB MTLStorageModeShared MTLHeapTypePlacement heap over the device region's
// pages (as the bundle does on a device without a Shared pool), puts A and B in it, and keeps it
// resident with MTLResidencySet. Three command buffers each clear A: one alone (the A-only
// control whose sync the range reduction keeps small), one with a dispatch that reaches B through
// the argument buffer and no explicit useResource:/useHeap:, and one with the same dispatch and an
// explicit useResource: of B (the control that proves the dispatch itself works). B's 16 words are
// changed through its CPU contents before each dispatch, and the test checks the dispatch read
// them (its writes are the changed words plus one) and the CPU reads its writes back.
// On a build whose sync names only A's image, the sibling command buffer reads stale bytes and
// its writes do not come back: the test fails there and passes on a build that also syncs B.
// Prints "done" where every word is right; exits 1 on a wrong word and 2 where the device or
// driver lacks the API the case needs, so an unsupported path is not a pass.
//
// The kernel below is compiled by scripts/build-guest.sh, which copies the lines between the
// markers into build/guest-shaders/metalheapresident.metal and links its metallib into
// __DATA,__metallib. The block is a comment to the C compiler and Metal source to that script.
/*
METALHEAPRESIDENT-BEGIN
#include <metal_stdlib>
using namespace metal;

struct SiblingArgs {
    texture_buffer<uint, access::read_write> words [[id(0)]];
};

kernel void sibling_add_one(device SiblingArgs& args [[buffer(0)]],
                            uint gid [[thread_position_in_grid]]) {
    uint4 value = args.words.read(gid);
    args.words.write(uint4(value.x + 1, 0, 0, 0), gid);
}
METALHEAPRESIDENT-END
*/
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <mach-o/getsect.h>
#include <mach-o/ldsyms.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int fail(const char* what) {
  printf("metalheapresident: %s\n", what);
  return 1;
}

static int unsupported(const char* what) {
  printf("metalheapresident: unsupported: %s\n", what);
  return 2;
}

// Commits `cb` and waits; prints why where it did not complete.
static int finish(id<MTLCommandBuffer> cb, const char* what) {
  [cb commit];
  [cb waitUntilCompleted];
  if (cb.status == MTLCommandBufferStatusCompleted) return 0;
  printf("metalheapresident: %s: the command buffer ended with status %lu%s%s\n", what,
         (unsigned long)cb.status, cb.error ? ": " : "",
         cb.error ? cb.error.localizedDescription.UTF8String : "");
  return 1;
}

// The colour A is cleared to, as the bytes getBytes: answers for a BGRA8Unorm texture.
static void clear_color(MTLClearColor color, uint8_t bytes[4]) {
  bytes[0] = (uint8_t)(color.blue * 255.0 + 0.5);
  bytes[1] = (uint8_t)(color.green * 255.0 + 0.5);
  bytes[2] = (uint8_t)(color.red * 255.0 + 0.5);
  bytes[3] = (uint8_t)(color.alpha * 255.0 + 0.5);
}

static int check_color(id<MTLTexture> texture, MTLClearColor color, NSUInteger width, NSUInteger height,
                       const char* what) {
  uint8_t want[4];
  clear_color(color, want);
  uint8_t* got = malloc(width * height * 4);
  if (got == NULL) return fail("no memory for a read-back");
  [texture getBytes:got bytesPerRow:width * 4 fromRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0];
  int bad = 0;
  for (NSUInteger i = 0; i < width * height; ++i) {
    const uint8_t* texel = got + i * 4;
    int wrong = 0;
    for (int c = 0; c < 4; ++c) wrong |= abs((int)texel[c] - (int)want[c]) > 1;
    if (!wrong) continue;
    if (bad++ < 3)
      printf("metalheapresident: %s: texel %lu is %u %u %u %u, expected %u %u %u %u\n", what,
             (unsigned long)i, texel[0], texel[1], texel[2], texel[3], want[0], want[1], want[2], want[3]);
  }
  if (bad) printf("metalheapresident: %s: %d of %lu texels wrong\n", what, bad,
                  (unsigned long)(width * height));
  free(got);
  return bad;
}

static int check_words(id<MTLBuffer> buffer, const uint32_t* want, NSUInteger count, const char* what) {
  const uint32_t* got = buffer.contents;
  if (got == NULL) return fail("a heap buffer has no CPU contents");
  int bad = 0;
  for (NSUInteger i = 0; i < count; ++i) {
    if (got[i] == want[i]) continue;
    if (bad++ < 3)
      printf("metalheapresident: %s: word %lu is 0x%08x, expected 0x%08x\n", what, (unsigned long)i,
             got[i], want[i]);
  }
  if (bad) printf("metalheapresident: %s: %d of %lu words wrong\n", what, bad, (unsigned long)count);
  return bad;
}

static int differences(const void* a, const void* b, NSUInteger bytes) {
  const uint32_t* pa = a;
  const uint32_t* pb = b;
  int different = 0;
  for (NSUInteger i = 0; i < bytes / 4; ++i) different += pa[i] != pb[i];
  return different;
}

int main(void) {
  @autoreleasepool {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!device) return fail("no Metal device");
    printf("metalheapresident: device \"%s\", unified memory %d\n", device.name.UTF8String,
           device.hasUnifiedMemory);
    if (!device.hasUnifiedMemory)
      return unsupported("the device has no unified memory, so a Shared heap texture is an image of "
                         "its own and the heap's bytes are not its image");

    unsigned long lib_size = 0;
    const uint8_t* lib = getsectiondata(&_mh_execute_header, "__DATA", "__metallib", &lib_size);
    if (lib == NULL || lib_size == 0) return unsupported("no metallib in the test's binary");
    NSError* error = nil;
    id<MTLLibrary> library = [device newLibraryWithData:dispatch_data_create(
                                                                    lib, lib_size, NULL,
                                                                    DISPATCH_DATA_DESTRUCTOR_DEFAULT)
                                                    error:&error];
    if (library == nil) return unsupported("the device makes no library of the test's metallib");
    id<MTLFunction> function = [library newFunctionWithName:@"sibling_add_one"];
    if (function == nil) return unsupported("the test's metallib has no sibling_add_one");
    id<MTLComputePipelineState> pipeline = [device newComputePipelineStateWithFunction:function error:&error];
    if (pipeline == nil) return unsupported("the device makes no compute pipeline of sibling_add_one");

    const NSUInteger width = 64, height = 64;
    const NSUInteger words = 16;
    const NSUInteger offsetA = 0;
    const NSUInteger offsetB = 4 * 1024 * 1024;
    const NSUInteger neighborOffset = offsetB + 64 * 1024;
    const NSUInteger neighborBytes = 4096;
    const NSUInteger heapBytes = 8 * 1024 * 1024;

    MTLTextureDescriptor* ad = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                  width:width
                                                                                 height:height
                                                                              mipmapped:NO];
    ad.usage = MTLTextureUsageRenderTarget;
    ad.storageMode = MTLStorageModeShared;
    const MTLSizeAndAlign sa = [device heapTextureSizeAndAlignWithDescriptor:ad];
    if (sa.size == 0) return unsupported("heapTextureSizeAndAlignWithDescriptor: answers no bytes");
    if (offsetB + words * 4 > heapBytes || neighborOffset + neighborBytes > heapBytes)
      return fail("the test's layout is past its heap");

    MTLHeapDescriptor* hd = [MTLHeapDescriptor new];
    hd.size = heapBytes;
    hd.storageMode = MTLStorageModeShared;
    hd.type = MTLHeapTypePlacement;
    id<MTLHeap> heap = [device newHeapWithDescriptor:hd];
    if (heap == nil) return unsupported("the device makes no MTLStorageModeShared MTLHeapTypePlacement heap");

    id<MTLTexture> target = [heap newTextureWithDescriptor:ad offset:offsetA];
    id<MTLBuffer> sibling = [heap newBufferWithLength:words * 4
                                             options:MTLResourceStorageModeShared
                                              offset:offsetB];
    MTLTextureDescriptor* vd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Uint
                                                                                  width:words
                                                                                 height:1
                                                                              mipmapped:NO];
    vd.textureType = MTLTextureTypeTextureBuffer;
    vd.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    vd.storageMode = MTLStorageModeShared;
    id<MTLTexture> view = [heap newTextureWithDescriptor:vd offset:offsetB];
    id<MTLBuffer> neighbor = [heap newBufferWithLength:neighborBytes
                                               options:MTLResourceStorageModeShared
                                                offset:neighborOffset];
    if (target == nil || sibling == nil || view == nil || neighbor == nil || sibling.contents == NULL ||
        neighbor.contents == NULL)
      return unsupported("the device makes no render target, buffer or texture-buffer view in a "
                         "Shared heap");
    // A buffer at the target's place is the heap's bytes there, which the pass's completion
    // writes the image's bytes into.
    id<MTLBuffer> targetProbe = [heap newBufferWithLength:sa.size
                                                   options:MTLResourceStorageModeShared
                                                    offset:offsetA];
    if (targetProbe == nil || targetProbe.contents == NULL)
      return unsupported("the device makes no CPU-reachable buffer in a Shared heap");

    MTLResourceID viewID = view.gpuResourceID;
    if (viewID._impl == 0) return unsupported("the texture-buffer view answers no gpuResourceID");
    id<MTLBuffer> arguments = [device newBufferWithLength:sizeof viewID options:MTLResourceStorageModeShared];
    if (arguments == nil || arguments.contents == NULL) return fail("no argument buffer");
    memcpy(arguments.contents, &viewID, sizeof viewID);

    MTLResidencySetDescriptor* rd = [MTLResidencySetDescriptor new];
    rd.initialCapacity = 1;
    id<MTLResidencySet> residency = [device newResidencySetWithDescriptor:rd error:&error];
    if (residency == nil) return unsupported("the device makes no MTLResidencySet");
    [residency addAllocation:heap];
    [residency commit];
    printf("metalheapresident: heap %lu bytes, target size %lu, sibling at %lu, residency allocations %lu\n",
           (unsigned long)heap.size, (unsigned long)sa.size, (unsigned long)offsetB,
           (unsigned long)residency.allocationCount);

    id<MTLCommandQueue> queue = [device newCommandQueue];
    if (queue == nil) return fail("no command queue");
    [queue addResidencySet:residency];

    // The target's bytes start as a sentinel no pass wrote; B's words and the neighbor's start
    // with values of their own.
    uint32_t sentinel = 0xa0a0a0a0u;
    uint32_t* probeSentinel = malloc(sa.size);
    if (probeSentinel == NULL) return fail("no memory for the sentinel");
    for (NSUInteger i = 0; i < sa.size / 4; ++i) ((uint32_t*)targetProbe.contents)[i] = sentinel;
    for (NSUInteger i = 0; i < sa.size / 4; ++i) probeSentinel[i] = sentinel;
    uint32_t* neighborWant = malloc(neighborBytes);
    uint32_t* before = malloc(words * sizeof(uint32_t));
    uint32_t* after = malloc(words * sizeof(uint32_t));
    if (neighborWant == NULL || before == NULL || after == NULL) return fail("no memory for the expected words");
    for (NSUInteger i = 0; i < neighborBytes / 4; ++i) {
      neighborWant[i] = 0x5a5a5a5au;
      ((uint32_t*)neighbor.contents)[i] = neighborWant[i];
    }

    // Clears A, then optionally dispatches the indirect sibling kernel, in one command buffer.
    int (^command)(MTLClearColor, BOOL, BOOL) = ^int(MTLClearColor color, BOOL dispatch, BOOL explicitUse) {
      id<MTLCommandBuffer> cb = [queue commandBuffer];
      MTLRenderPassDescriptor* rp = [MTLRenderPassDescriptor renderPassDescriptor];
      rp.colorAttachments[0].texture = target;
      rp.colorAttachments[0].loadAction = MTLLoadActionClear;
      rp.colorAttachments[0].clearColor = color;
      rp.colorAttachments[0].storeAction = MTLStoreActionStore;
      id<MTLRenderCommandEncoder> re = [cb renderCommandEncoderWithDescriptor:rp];
      [re endEncoding];
      if (dispatch) {
        id<MTLComputeCommandEncoder> ce = [cb computeCommandEncoder];
        [ce setComputePipelineState:pipeline];
        if (explicitUse)
          [ce useResource:sibling usage:MTLResourceUsageRead | MTLResourceUsageWrite];
        [ce setBuffer:arguments offset:0 atIndex:0];
        [ce dispatchThreadgroups:MTLSizeMake(words, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
        [ce endEncoding];
      }
      return finish(cb, dispatch ? "the target and sibling's command buffer" : "the target's command buffer");
    };

    const MTLClearColor blue = MTLClearColorMake(0, 0, 1, 1);
    const MTLClearColor red = MTLClearColorMake(1, 0, 0, 1);
    const MTLClearColor green = MTLClearColorMake(0, 1, 0, 1);
    int bad = 0;

    // 1. A alone: the target's pass and the heap's bytes at its place, with B untouched. This is
    //    the A-only control whose sync is the image's range alone.
    for (NSUInteger i = 0; i < words; ++i) ((uint32_t*)sibling.contents)[i] = 0x1000u + (uint32_t)i;
    if (command(blue, NO, NO)) return 1;
    bad += check_color(target, blue, width, height, "the A-only control: the target");
    for (NSUInteger i = 0; i < words; ++i) before[i] = 0x1000u + (uint32_t)i;
    bad += check_words(sibling, before, words, "the A-only control: the sibling");
    if (differences(targetProbe.contents, probeSentinel, sa.size) == 0) {
      printf("metalheapresident: the A-only control: the target's heap bytes did not change\n");
      ++bad;
    }
    bad += check_words(neighbor, neighborWant, neighborBytes / 4, "the A-only control: the neighbor");
    printf("metalheapresident: the A-only control: the target's clear and its heap bytes, the sibling untouched\n");

    // 2. The sibling reached only through the argument buffer, the heap held by the residency
    //    set: B's changed words must reach the kernel and its results come back.
    for (NSUInteger i = 0; i < words; ++i) ((uint32_t*)sibling.contents)[i] = 0x2000u + (uint32_t)i;
    if (command(red, YES, NO)) return 1;
    bad += check_color(target, red, width, height, "the sibling command buffer: the target");
    for (NSUInteger i = 0; i < words; ++i) after[i] = (0x2000u + (uint32_t)i) + 1;
    bad += check_words(sibling, after, words, "the sibling command buffer: the sibling's read and write");
    bad += check_words(neighbor, neighborWant, neighborBytes / 4, "the sibling command buffer: the neighbor");
    printf("metalheapresident: the sibling command buffer: the kernel's indirect read and write\n");

    // 3. The same dispatch with an explicit useResource: of B: proof the kernel and argument
    //    buffer work, so a failure above is the sync the indirect use did not name.
    for (NSUInteger i = 0; i < words; ++i) ((uint32_t*)sibling.contents)[i] = 0x3000u + (uint32_t)i;
    if (command(green, YES, YES)) return 1;
    bad += check_color(target, green, width, height, "the explicit-use control: the target");
    for (NSUInteger i = 0; i < words; ++i) after[i] = (0x3000u + (uint32_t)i) + 1;
    bad += check_words(sibling, after, words, "the explicit-use control: the sibling's read and write");
    bad += check_words(neighbor, neighborWant, neighborBytes / 4, "the explicit-use control: the neighbor");
    printf("metalheapresident: the explicit-use control: the same kernel with useResource: of the sibling\n");

    free(probeSentinel);
    free(neighborWant);
    free(before);
    free(after);
    if (bad) return 1;
    printf("done\n");
    return 0;
  }
}