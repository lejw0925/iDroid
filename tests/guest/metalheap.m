// SPDX-License-Identifier: GPL-3.0-or-later

// Two textures suballocated in one MTLStorageModeShared MTLHeapTypePlacement heap, at offset 0
// and at a nonzero offset, written and read through Metal's defined APIs only: replaceRegion:
// and getBytes: for the CPU, and MTL blits for the GPU, across command buffers that complete
// before each check. No CPU pointer aliases a texture's placement: an optimal image's bytes are
// not a row-ordered buffer. A disjoint buffer beside the textures, whose bytes the CPU owns,
// keeps its sentinel at every boundary, and each texture's full image is checked exactly after
// every transition, including the other texture's image.
//   metalheap [WIDTH HEIGHT]
// Device recipe, which starts a GPU host and ikernel of this build beside a running app system:
//   IDROID_TARGET=app scripts/test-gpu.sh /usr/local/bin/metalheap
// Its logs are build/gpu/guest.log and build/gpu/host.log; copy them before the next run.
// Prints "done" when every image and the neighbor are exact; exits 1 on a wrong pixel, and 2
// where the device makes no Shared heap, no texture in it, or no CPU-reachable heap buffer (a
// checked missing capability).
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int fail(const char* what) {
  printf("metalheap: %s\n", what);
  return 1;
}

static int unsupported(const char* what) {
  printf("metalheap: unsupported: %s\n", what);
  return 2;
}

static NSUInteger align_up(NSUInteger value, NSUInteger alignment) {
  return alignment ? (value + alignment - 1) / alignment * alignment : value;
}

// A distinct full pattern per phase and place.
static uint32_t pattern(uint32_t salt, NSUInteger i) { return (salt << 24) | (uint32_t)(0x1000 + i); }

static void fill(uint32_t* words, NSUInteger count, uint32_t salt) {
  for (NSUInteger i = 0; i < count; ++i) words[i] = pattern(salt, i);
}

static int compare(const char* what, const uint32_t* got, const uint32_t* want, NSUInteger count) {
  int bad = 0;
  for (NSUInteger i = 0; i < count; ++i) {
    if (got[i] == want[i]) continue;
    if (bad++ < 3)
      printf("metalheap: %s: word %lu is 0x%08x, expected 0x%08x\n", what, (unsigned long)i, got[i],
             want[i]);
  }
  if (bad) printf("metalheap: %s: %d of %lu words wrong\n", what, bad, (unsigned long)count);
  return bad;
}

static int check_texture(id<MTLTexture> texture, const uint32_t* want, NSUInteger width, NSUInteger height,
                         const char* what) {
  uint32_t* got = malloc(width * height * 4);
  if (got == NULL) return fail("no memory for a read-back");
  [texture getBytes:got bytesPerRow:width * 4 fromRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0];
  const int bad = compare(what, got, want, width * height);
  free(got);
  return bad;
}

static int check_buffer(id<MTLBuffer> buffer, const uint32_t* want, NSUInteger count, const char* what) {
  if (buffer.contents == NULL) return fail("a heap buffer has no CPU contents");
  return compare(what, buffer.contents, want, count);
}

static void replace_texture(id<MTLTexture> texture, const uint32_t* bytes, NSUInteger width, NSUInteger height) {
  [texture replaceRegion:MTLRegionMake2D(0, 0, width, height)
              mipmapLevel:0
                withBytes:bytes
              bytesPerRow:width * 4];
}

static int finish(id<MTLCommandBuffer> cb, const char* what) {
  [cb commit];
  [cb waitUntilCompleted];
  if (cb.status == MTLCommandBufferStatusCompleted) return 0;
  printf("metalheap: %s: the command buffer ended with status %lu%s%s\n", what, (unsigned long)cb.status,
         cb.error ? ": " : "", cb.error ? cb.error.localizedDescription.UTF8String : "");
  return 1;
}

static int blit_to_texture(id<MTLCommandQueue> queue, id<MTLBuffer> source, id<MTLTexture> texture, NSUInteger width,
                           NSUInteger height) {
  id<MTLCommandBuffer> cb = [queue commandBuffer];
  id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
  [be copyFromBuffer:source
           sourceOffset:0
      sourceBytesPerRow:width * 4
    sourceBytesPerImage:width * height * 4
             sourceSize:MTLSizeMake(width, height, 1)
              toTexture:texture
       destinationSlice:0
       destinationLevel:0
      destinationOrigin:MTLOriginMake(0, 0, 0)];
  [be endEncoding];
  return finish(cb, "a buffer-to-texture blit");
}

static int blit_from_texture(id<MTLCommandQueue> queue, id<MTLTexture> texture, id<MTLBuffer> destination,
                             NSUInteger width, NSUInteger height) {
  id<MTLCommandBuffer> cb = [queue commandBuffer];
  id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
  [be copyFromTexture:texture
           sourceSlice:0
           sourceLevel:0
           sourceOrigin:MTLOriginMake(0, 0, 0)
             sourceSize:MTLSizeMake(width, height, 1)
               toBuffer:destination
      destinationOffset:0
 destinationBytesPerRow:width * 4
destinationBytesPerImage:width * height * 4];
  [be endEncoding];
  return finish(cb, "a texture-to-buffer blit");
}

static int blit_texture(id<MTLCommandQueue> queue, id<MTLTexture> source, id<MTLTexture> destination,
                        NSUInteger width, NSUInteger height) {
  id<MTLCommandBuffer> cb = [queue commandBuffer];
  id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
  [be copyFromTexture:source
           sourceSlice:0
           sourceLevel:0
           sourceOrigin:MTLOriginMake(0, 0, 0)
             sourceSize:MTLSizeMake(width, height, 1)
              toTexture:destination
       destinationSlice:0
       destinationLevel:0
      destinationOrigin:MTLOriginMake(0, 0, 0)];
  [be endEncoding];
  return finish(cb, "a texture-to-texture blit");
}

int main(int argc, char** argv) {
  @autoreleasepool {
    const NSUInteger width = argc > 2 ? (NSUInteger)atoi(argv[1]) : 64;
    const NSUInteger height = argc > 2 ? (NSUInteger)atoi(argv[2]) : 64;
    if (width == 0 || height == 0) return fail("a zero width or height");
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!device) return fail("no Metal device");
    printf("metalheap: device \"%s\", unified memory %d\n", device.name.UTF8String, device.hasUnifiedMemory);

    MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                  width:width
                                                                                 height:height
                                                                              mipmapped:NO];
    td.usage = MTLTextureUsageShaderRead;
    td.storageMode = MTLStorageModeShared;
    const MTLSizeAndAlign sa = [device heapTextureSizeAndAlignWithDescriptor:td];
    if (sa.size == 0) return unsupported("heapTextureSizeAndAlignWithDescriptor: answers no bytes");
    const NSUInteger align = sa.align ? sa.align : 256;
    const NSUInteger texelBytes = width * height * 4;
    const NSUInteger words = texelBytes / 4;
    const NSUInteger offset0 = 0;
    const NSUInteger offset1 = align_up(sa.size, align);
    const NSUInteger neighborOffset = align_up(offset1 + sa.size, 256);
    const NSUInteger neighborBytes = 4096;
    NSUInteger heapBytes = align_up(neighborOffset + neighborBytes, 16384);
    if (heapBytes < 2 * 1024 * 1024) heapBytes = 2 * 1024 * 1024;

    MTLHeapDescriptor* hd = [MTLHeapDescriptor new];
    hd.size = heapBytes;
    hd.storageMode = MTLStorageModeShared;
    hd.type = MTLHeapTypePlacement;
    id<MTLHeap> heap = [device newHeapWithDescriptor:hd];
    if (heap == nil) return unsupported("the device makes no MTLStorageModeShared MTLHeapTypePlacement heap");
    if (heap.storageMode != MTLStorageModeShared || heap.type != MTLHeapTypePlacement)
      return fail("the heap does not answer the Shared placement it was made with");
    printf("metalheap: heap %lu bytes, texture size %lu align %lu, offsets 0 and %lu, neighbor at %lu\n",
           (unsigned long)heap.size, (unsigned long)sa.size, (unsigned long)align, (unsigned long)offset1,
           (unsigned long)neighborOffset);
    if (sa.size < texelBytes) return fail("the heap texture's size is smaller than its image");

    id<MTLTexture> texture0 = [heap newTextureWithDescriptor:td offset:offset0];
    id<MTLTexture> texture1 = [heap newTextureWithDescriptor:td offset:offset1];
    id<MTLBuffer> neighbor = [heap newBufferWithLength:neighborBytes
                                               options:MTLResourceStorageModeShared
                                                offset:neighborOffset];
    if (texture0 == nil || texture1 == nil)
      return unsupported("the device makes no texture in a Shared heap at the offsets asked for");
    if (neighbor == nil || neighbor.contents == NULL)
      return unsupported("the device makes no CPU-reachable buffer in a Shared heap");

    id<MTLCommandQueue> queue = [device newCommandQueue];
    if (queue == nil) return fail("no command queue");
    id<MTLBuffer> upload = [device newBufferWithLength:texelBytes options:MTLResourceStorageModeShared];
    id<MTLBuffer> readback = [device newBufferWithLength:texelBytes options:MTLResourceStorageModeShared];
    uint32_t* want0 = malloc(texelBytes);
    uint32_t* want1 = malloc(texelBytes);
    uint32_t* neighborWant = malloc(neighborBytes);
    if (queue == nil || upload == nil || readback == nil || want0 == NULL || want1 == NULL ||
        neighborWant == NULL)
      return fail("no staging buffer or expected-words memory");

    fill(want0, words, 0x10);
    fill(want1, words, 0x20);
    fill(neighborWant, neighborBytes / 4, 0x50);
    memcpy(neighbor.contents, neighborWant, neighborBytes);
    int bad = 0;

    // 1. The CPU writes both textures with replaceRegion:; both full images and the neighbor
    //    are exact. The two textures are at different offsets, the second nonzero.
    replace_texture(texture0, want0, width, height);
    replace_texture(texture1, want1, width, height);
    bad += check_texture(texture0, want0, width, height, "phase 1: texture 0 after replaceRegion:");
    bad += check_texture(texture1, want1, width, height, "phase 1: texture 1 after replaceRegion:");
    bad += check_buffer(neighbor, neighborWant, neighborBytes / 4, "phase 1: the neighbor");
    printf("metalheap: phase 1: replaceRegion: into textures 0 and %lu, both images exact\n",
           (unsigned long)offset1);

    // 2. A GPU blit writes texture 0; its image is the new pattern, texture 1 keeps its own.
    fill(upload.contents, words, 0x30);
    fill(want0, words, 0x30);
    if (blit_to_texture(queue, upload, texture0, width, height)) return 1;
    bad += check_texture(texture0, want0, width, height, "phase 2: texture 0 after the GPU blit");
    bad += check_texture(texture1, want1, width, height, "phase 2: texture 1");
    bad += check_buffer(neighbor, neighborWant, neighborBytes / 4, "phase 2: the neighbor");
    printf("metalheap: phase 2: a GPU blit into texture 0\n");

    // 3. A GPU blit reads texture 0 into a buffer; getBytes and the readback agree.
    if (blit_from_texture(queue, texture0, readback, width, height)) return 1;
    bad += compare("phase 3: the GPU's read of texture 0", readback.contents, want0, words);
    bad += check_texture(texture0, want0, width, height, "phase 3: texture 0");
    bad += check_texture(texture1, want1, width, height, "phase 3: texture 1");
    bad += check_buffer(neighbor, neighborWant, neighborBytes / 4, "phase 3: the neighbor");
    printf("metalheap: phase 3: a GPU blit out of texture 0\n");

    // 4. A GPU blit copies texture 0 into texture 1 at the nonzero offset; both are the same.
    if (blit_texture(queue, texture0, texture1, width, height)) return 1;
    fill(want1, words, 0x30);
    bad += check_texture(texture0, want0, width, height, "phase 4: texture 0");
    bad += check_texture(texture1, want1, width, height, "phase 4: texture 1 after the blit");
    bad += check_buffer(neighbor, neighborWant, neighborBytes / 4, "phase 4: the neighbor");
    printf("metalheap: phase 4: a GPU texture-to-texture blit at offset %lu\n", (unsigned long)offset1);

    // 5. The CPU writes texture 1 again; texture 0 keeps the GPU's data.
    fill(want1, words, 0x40);
    replace_texture(texture1, want1, width, height);
    bad += check_texture(texture0, want0, width, height, "phase 5: texture 0");
    bad += check_texture(texture1, want1, width, height, "phase 5: texture 1 after replaceRegion:");
    bad += check_buffer(neighbor, neighborWant, neighborBytes / 4, "phase 5: the neighbor");
    printf("metalheap: phase 5: replaceRegion: into texture 1 at offset %lu\n", (unsigned long)offset1);

    // 6. The GPU reads texture 1; its image and the readback are the CPU's pattern.
    if (blit_from_texture(queue, texture1, readback, width, height)) return 1;
    bad += compare("phase 6: the GPU's read of texture 1", readback.contents, want1, words);
    bad += check_texture(texture0, want0, width, height, "phase 6: texture 0");
    bad += check_texture(texture1, want1, width, height, "phase 6: texture 1");
    bad += check_buffer(neighbor, neighborWant, neighborBytes / 4, "phase 6: the neighbor");
    printf("metalheap: phase 6: a GPU blit out of texture 1\n");

    // 7. Another GPU write to texture 0 leaves texture 1 and the neighbor as they were.
    fill(upload.contents, words, 0x60);
    fill(want0, words, 0x60);
    if (blit_to_texture(queue, upload, texture0, width, height)) return 1;
    bad += check_texture(texture0, want0, width, height, "phase 7: texture 0");
    bad += check_texture(texture1, want1, width, height, "phase 7: texture 1");
    bad += check_buffer(neighbor, neighborWant, neighborBytes / 4, "phase 7: the neighbor");
    printf("metalheap: phase 7: a later GPU write to texture 0\n");

    free(want0);
    free(want1);
    free(neighborWant);
    if (bad) return 1;
    printf("done\n");
    return 0;
  }
}