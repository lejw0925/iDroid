// SPDX-License-Identifier: GPL-3.0-or-later

// The resident sibling of a texture in a Shared heap, with defined access throughout: a render
// target A at offset 0, and a buffer B at a nonzero offset reached by a compute kernel only
// through a texture-buffer view of B named by an argument buffer, while a committed residency
// set holds the heap. B's bytes are the CPU's own and the view is the buffer's, so the kernel's
// read and write are defined bytes on both sides. The A-only clear and readback run before any
// dispatch; the two controls (A-only, and the same dispatch with an explicit useResource: of the
// actual view) must pass before an indirect-arm mismatch is attributed to the sync.
//   metalheapresident [aonly]
//     aonly   the isolated A attachment: the heap, A and the committed residency set, one
//             clear and its getBytes: readback, no sibling and no dispatch. Run it alone and
//             compare the host's rt-copied-writable-in-compared-bytes and
//             rt-copied-writable-back-compared-bytes for the baseline and candidate runs; the
//             full mode adds the other arms' copies.
//     (none)  the full case: the A-only control, the indirect sibling, and the explicit view.
// Device recipe, which starts a GPU host and ikernel of this build beside a running app system:
//   IDROID_TARGET=app scripts/test-gpu.sh /usr/local/bin/metalheapresident
//   IDROID_TARGET=app scripts/test-gpu.sh /usr/local/bin/metalheapresident aonly
// Its logs are build/gpu/guest.log and build/gpu/host.log; copy them before the next run.
// Prints "done" when the arms hold; exits 1 on a wrong byte, a control failure, or a broken
// packaging (missing metallib or function, a library or pipeline NSError); 2 for a checked
// missing capability (no Shared heap or texture in it, no buffer-backed view, no residency set,
// argument buffers below tier 2, no read-write textures, a view without ShaderWrite).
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

static int finish(id<MTLCommandBuffer> cb, const char* what) {
  [cb commit];
  [cb waitUntilCompleted];
  if (cb.status == MTLCommandBufferStatusCompleted) return 0;
  printf("metalheapresident: %s: the command buffer ended with status %lu%s%s\n", what,
         (unsigned long)cb.status, cb.error ? ": " : "",
         cb.error ? cb.error.localizedDescription.UTF8String : "");
  return 1;
}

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

static void fill_pattern(uint32_t* words, NSUInteger count, uint32_t salt) {
  for (NSUInteger i = 0; i < count; ++i) words[i] = (salt << 24) | (uint32_t)(0x1000 + i);
}

static int check_words(id<MTLBuffer> buffer, const uint32_t* want, NSUInteger count, const char* what) {
  if (buffer.contents == NULL) return fail("the sibling buffer has no CPU contents");
  const uint32_t* got = buffer.contents;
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

static int clear_target(id<MTLCommandQueue> queue, id<MTLTexture> target, MTLClearColor color) {
  id<MTLCommandBuffer> cb = [queue commandBuffer];
  MTLRenderPassDescriptor* rp = [MTLRenderPassDescriptor renderPassDescriptor];
  rp.colorAttachments[0].texture = target;
  rp.colorAttachments[0].loadAction = MTLLoadActionClear;
  rp.colorAttachments[0].clearColor = color;
  rp.colorAttachments[0].storeAction = MTLStoreActionStore;
  id<MTLRenderCommandEncoder> re = [cb renderCommandEncoderWithDescriptor:rp];
  [re endEncoding];
  return finish(cb, "the target's clear");
}

int main(int argc, char** argv) {
  @autoreleasepool {
    const BOOL aonly = argc > 1 && strcmp(argv[1], "aonly") == 0;
    if (argc > 1 && !aonly) {
      printf("metalheapresident: usage: metalheapresident [aonly]\n");
      return 1;
    }
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!device) return fail("no Metal device");
    const NSUInteger argumentBuffersTier =
        device.argumentBuffersSupport == MTLArgumentBuffersTier2 ? 2 : 1;
    printf("metalheapresident: device \"%s\", unified memory %d, argument buffers tier %lu, "
           "read-write textures %lu\n",
           device.name.UTF8String, device.hasUnifiedMemory, (unsigned long)argumentBuffersTier,
           (unsigned long)device.readWriteTextureSupport);

    const NSUInteger width = 64, height = 64;
    const NSUInteger words = 16;
    const NSUInteger pitch = 256;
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
    if (offsetB + pitch > heapBytes || neighborOffset + neighborBytes > heapBytes)
      return fail("the test's layout is past its heap");

    MTLHeapDescriptor* hd = [MTLHeapDescriptor new];
    hd.size = heapBytes;
    hd.storageMode = MTLStorageModeShared;
    hd.type = MTLHeapTypePlacement;
    id<MTLHeap> heap = [device newHeapWithDescriptor:hd];
    if (heap == nil) return unsupported("the device makes no MTLStorageModeShared MTLHeapTypePlacement heap");
    if (heap.storageMode != MTLStorageModeShared || heap.type != MTLHeapTypePlacement)
      return fail("the heap does not answer the Shared placement it was made with");

    id<MTLTexture> target = [heap newTextureWithDescriptor:ad offset:offsetA];
    if (target == nil) return unsupported("the device makes no render target in a Shared heap");

    MTLResidencySetDescriptor* rd = [MTLResidencySetDescriptor new];
    rd.initialCapacity = 1;
    NSError* error = nil;
    id<MTLResidencySet> residency = [device newResidencySetWithDescriptor:rd error:&error];
    if (residency == nil) return unsupported("the device makes no MTLResidencySet");
    [residency addAllocation:heap];
    [residency commit];
    if (![residency containsAllocation:heap])
      return fail("the committed residency set does not contain the heap");
    printf("metalheapresident: heap %lu bytes, target size %lu, target at %lu, residency allocations %lu\n",
           (unsigned long)heap.size, (unsigned long)sa.size, (unsigned long)offsetA,
           (unsigned long)residency.allocationCount);

    id<MTLCommandQueue> queue = [device newCommandQueue];
    if (queue == nil) return fail("no command queue");
    [queue addResidencySet:residency];

    const MTLClearColor blue = MTLClearColorMake(0, 0, 1, 1);
    const MTLClearColor red = MTLClearColorMake(1, 0, 0, 1);
    const MTLClearColor green = MTLClearColorMake(0, 1, 0, 1);

    // The isolated A attachment: one clear and its readback, before any sibling exists. Its run
    // alone is the copy-range measurement for the A attachment.
    if (aonly) {
      if (clear_target(queue, target, blue)) return 1;
      const int bad = check_color(target, blue, width, height, "aonly: the target after its clear");
      if (bad) return 1;
      printf("metalheapresident: aonly: the target's clear and readback\n");
      printf("done\n");
      return 0;
    }

    if (device.argumentBuffersSupport != MTLArgumentBuffersTier2)
      return unsupported("argument buffers below tier 2 cannot carry a raw texture resource ID");
    if (device.readWriteTextureSupport == MTLReadWriteTextureTierNone)
      return unsupported("the device supports no read-write textures");

    unsigned long lib_size = 0;
    const uint8_t* lib = getsectiondata(&_mh_execute_header, "__DATA", "__metallib", &lib_size);
    if (lib == NULL || lib_size == 0)
      return fail("the test's metallib is not in the binary (packaging)");
    id<MTLLibrary> library = [device newLibraryWithData:dispatch_data_create(
                                                                    lib, lib_size, NULL,
                                                                    DISPATCH_DATA_DESTRUCTOR_DEFAULT)
                                                    error:&error];
    if (library == nil) {
      printf("metalheapresident: no library: %s\n",
             error ? error.localizedDescription.UTF8String : "no error");
      return 1;
    }
    id<MTLFunction> function = [library newFunctionWithName:@"sibling_add_one"];
    if (function == nil) return fail("the test's metallib has no sibling_add_one (packaging)");
    id<MTLComputePipelineState> pipeline = [device newComputePipelineStateWithFunction:function error:&error];
    if (pipeline == nil) {
      printf("metalheapresident: no compute pipeline: %s\n",
             error ? error.localizedDescription.UTF8String : "no error");
      return 1;
    }

    // B is a real heap buffer; the view is the buffer's own R32Uint texture buffer, so the
    // kernel's bytes and the CPU's contents are one memory.
    id<MTLBuffer> sibling = [heap newBufferWithLength:pitch options:MTLResourceStorageModeShared offset:offsetB];
    if (sibling == nil || sibling.contents == NULL)
      return unsupported("the device makes no CPU-reachable buffer for the sibling in a Shared heap");
    MTLTextureDescriptor* vd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Uint
                                                                                  width:words
                                                                                 height:1
                                                                              mipmapped:NO];
    vd.textureType = MTLTextureTypeTextureBuffer;
    vd.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    vd.storageMode = MTLStorageModeShared;
    id<MTLTexture> view = [sibling newTextureWithDescriptor:vd offset:0 bytesPerRow:pitch];
    if (view == nil) return unsupported("the device makes no R32Uint texture-buffer view of a heap buffer");
    if (view.buffer != sibling) return fail("the texture is not the sibling buffer's view");
    if (view.bufferOffset != 0 || view.bufferBytesPerRow != pitch)
      return fail("the view does not answer the buffer offset and pitch it was made with");
    if ((view.usage & MTLTextureUsageShaderWrite) == 0)
      return unsupported("the texture-buffer view does not answer ShaderWrite");
    if (view.gpuResourceID._impl == 0) return fail("the texture-buffer view answers no gpuResourceID");
    printf("metalheapresident: the view's buffer is the sibling; usage 0x%lx includes ShaderWrite\n",
           (unsigned long)view.usage);
    printf("metalheapresident: sibling at %lu, view over the sibling (offset %lu, pitch %lu), "
           "gpuResourceID %#llx\n",
           (unsigned long)offsetB, (unsigned long)view.bufferOffset, (unsigned long)view.bufferBytesPerRow,
           (unsigned long long)view.gpuResourceID._impl);

    id<MTLBuffer> neighbor = [heap newBufferWithLength:neighborBytes
                                               options:MTLResourceStorageModeShared
                                                offset:neighborOffset];
    if (neighbor == nil || neighbor.contents == NULL)
      return unsupported("the device makes no CPU-reachable neighbor buffer in a Shared heap");
    id<MTLBuffer> arguments = [device newBufferWithLength:sizeof(MTLResourceID)
                                                 options:MTLResourceStorageModeShared];
    if (arguments == nil || arguments.contents == NULL) return fail("no argument buffer");
    const MTLResourceID viewID = view.gpuResourceID;
    memcpy(arguments.contents, &viewID, sizeof viewID);

    uint32_t* want = malloc(words * sizeof(uint32_t));
    uint32_t* neighborWant = malloc(neighborBytes);
    if (want == NULL || neighborWant == NULL) return fail("no memory for the expected words");
    for (NSUInteger i = 0; i < neighborBytes / 4; ++i) neighborWant[i] = 0x5a5a5a5au;
    memcpy(neighbor.contents, neighborWant, neighborBytes);

    // Clears A, then optionally dispatches through the argument buffer. The explicit control
    // declares the actual view; the indirect arm declares nothing.
    int (^run)(MTLClearColor, BOOL, BOOL) = ^int(MTLClearColor color, BOOL dispatch, BOOL explicitUse) {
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
        if (explicitUse) [ce useResource:view usage:MTLResourceUsageRead | MTLResourceUsageWrite];
        [ce setBuffer:arguments offset:0 atIndex:0];
        [ce dispatchThreadgroups:MTLSizeMake(words, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
        [ce endEncoding];
      }
      return finish(cb, dispatch ? "the target and sibling's command buffer" : "the target's command buffer");
    };

    // 1. The bare A clear and readback, before any dispatch; the sibling and neighbor are
    //    untouched at their full initial patterns.
    fill_pattern(want, words, 0x10);
    memcpy(sibling.contents, want, words * sizeof(uint32_t));
    if (run(blue, NO, NO)) return 1;
    int aonly_bad = check_color(target, blue, width, height, "the A-only control: the target");
    fill_pattern(want, words, 0x10);
    aonly_bad += check_words(sibling, want, words, "the A-only control: the sibling");
    aonly_bad += check_words(neighbor, neighborWant, neighborBytes / 4, "the A-only control: the neighbor");
    const BOOL aonly_ok = aonly_bad == 0;
    printf("metalheapresident: the A-only control: the target's clear and the untouched sibling\n");

    // 2. The sibling reached only through the argument buffer: the CPU's changed bytes must
    //    reach the kernel and its results come back.
    fill_pattern(want, words, 0x20);
    memcpy(sibling.contents, want, words * sizeof(uint32_t));
    if (run(red, YES, NO)) return 1;
    int indirect_bad = check_color(target, red, width, height, "the indirect arm: the target");
    for (NSUInteger i = 0; i < words; ++i) want[i] += 1;
    indirect_bad += check_words(sibling, want, words, "the indirect arm: the sibling's read and write");
    indirect_bad += check_words(neighbor, neighborWant, neighborBytes / 4, "the indirect arm: the neighbor");
    const BOOL indirect_ok = indirect_bad == 0;
    printf("metalheapresident: the indirect arm: the argument buffer's view, no explicit use\n");

    // 3. The same dispatch with the actual view declared: proof the kernel and argument buffer
    //    work, so an indirect-arm failure is the sync and not the dispatch.
    fill_pattern(want, words, 0x30);
    memcpy(sibling.contents, want, words * sizeof(uint32_t));
    if (run(green, YES, YES)) return 1;
    int explicit_bad = check_color(target, green, width, height, "the explicit-view control: the target");
    for (NSUInteger i = 0; i < words; ++i) want[i] += 1;
    explicit_bad += check_words(sibling, want, words, "the explicit-view control: the sibling's read and write");
    explicit_bad += check_words(neighbor, neighborWant, neighborBytes / 4, "the explicit-view control: the neighbor");
    const BOOL explicit_ok = explicit_bad == 0;
    printf("metalheapresident: the explicit-view control: useResource: of the actual view\n");

    printf("metalheapresident: arms: A-only %s, indirect %s, explicit view %s\n", aonly_ok ? "pass" : "FAIL",
           indirect_ok ? "pass" : "FAIL", explicit_ok ? "pass" : "FAIL");
    if (!aonly_ok || !explicit_ok) {
      printf("metalheapresident: the A-only and explicit-view controls must pass; the indirect arm's "
             "result is not attributable\n");
      return 1;
    }
    if (!indirect_ok) {
      printf("metalheapresident: the indirect sibling failed while both controls passed: the sync "
             "missed the argument buffer's view\n");
      return 1;
    }
    free(want);
    free(neighborWant);
    printf("done\n");
    return 0;
  }
}