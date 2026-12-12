// SPDX-License-Identifier: GPL-3.0-or-later

// Textures placed in a Shared heap over the guest's own pages: two at different offsets, one of
// them nonzero, written by the GPU and read back across command buffers, with the heap's bytes
// at each place checked as they go and a buffer beside them kept as it was.
//   metalheap [WIDTH HEIGHT]
// A Shared heap holds a texture's image in the heap's memory on a device with unified memory
// (an integrated GPU), which this test asks first. The heap lies over the device region's
// pages, and the heap's bytes at a texture's place are its image's (in the GPU's layout, not
// row order), so the test reads them through a buffer placed at the texture's offset, as it
// reads a Shared heap's buffer. A command buffer that uses the texture copies the guest's
// changed heap bytes in, and its completion writes the GPU's changed bytes back. The test:
//  - has the GPU write each texture and checks the image through getBytes: and that the heap's
//    bytes at its place changed away from the sentinel the test put there;
//  - reads those bytes, changes every word, checks the GPU's read of the image changes, puts
//    the bytes back, and checks the GPU's read is the original image exactly: a copy-in that
//    missed any of the texture's place, or took a wrong one, fails the restore;
//  - checks the other texture's place and a buffer after both, which no command buffer uses,
//    stay as they were after every command buffer.
// Prints "done" where every byte is what it should be; exits 1 on a wrong byte and 2 where the
// device makes no such heap or texture, so an unsupported driver is not a pass.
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

// The test's patterns: a word per texel, different from phase to phase and from place to place.
static uint32_t pattern(uint32_t salt, NSUInteger i) { return (salt << 24) | (uint32_t)(0x1000 + i); }

static void fill(uint32_t* words, NSUInteger count, uint32_t salt) {
  for (NSUInteger i = 0; i < count; ++i) words[i] = pattern(salt, i);
}

// Prints the words of `got` that are not `want`, the first three with their places.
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

// How many words of `bytes` differ between `a` and `b`.
static int differences(const void* a, const void* b, NSUInteger bytes) {
  const uint32_t* pa = a;
  const uint32_t* pb = b;
  int different = 0;
  for (NSUInteger i = 0; i < bytes / 4; ++i) different += pa[i] != pb[i];
  return different;
}

static int check_heap_bytes(id<MTLBuffer> buffer, const void* want, NSUInteger bytes, const char* what) {
  if (buffer.contents == NULL) return fail("a heap buffer has no CPU contents");
  const int bad = differences(buffer.contents, want, bytes);
  if (bad)
    printf("metalheap: %s: %d of %lu heap words differ\n", what, bad, (unsigned long)(bytes / 4));
  return bad;
}

static int check_heap_word(id<MTLBuffer> buffer, uint32_t word, NSUInteger count, const char* what) {
  if (buffer.contents == NULL) return fail("a heap buffer has no CPU contents");
  const uint32_t* got = buffer.contents;
  int bad = 0;
  for (NSUInteger i = 0; i < count; ++i) {
    if (got[i] == word) continue;
    if (bad++ < 3)
      printf("metalheap: %s: word %lu is 0x%08x, expected 0x%08x\n", what, (unsigned long)i, got[i], word);
  }
  if (bad) printf("metalheap: %s: %d of %lu words wrong\n", what, bad, (unsigned long)count);
  return bad;
}

static int check_texture(id<MTLTexture> texture, const uint32_t* want, NSUInteger width, NSUInteger height,
                         const char* what) {
  const NSUInteger count = width * height;
  uint32_t* got = malloc(count * 4);
  if (got == NULL) return fail("no memory for a read-back");
  [texture getBytes:got bytesPerRow:width * 4 fromRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0];
  const int bad = compare(what, got, want, count);
  free(got);
  return bad;
}

// Commits `cb` and waits; prints why where it did not complete.
static int finish(id<MTLCommandBuffer> cb, const char* what) {
  [cb commit];
  [cb waitUntilCompleted];
  if (cb.status == MTLCommandBufferStatusCompleted) return 0;
  printf("metalheap: %s: the command buffer ended with status %lu%s%s\n", what, (unsigned long)cb.status,
         cb.error ? ": " : "", cb.error ? cb.error.localizedDescription.UTF8String : "");
  return 1;
}

static int blit_to_texture(id<MTLCommandQueue> queue, id<MTLBuffer> source, id<MTLTexture> texture, NSUInteger width,
                           NSUInteger height, const char* what) {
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
  return finish(cb, what);
}

// Copies the whole texture into `destination`, a buffer the CPU reads.
static int read_texture(id<MTLCommandQueue> queue, id<MTLTexture> texture, id<MTLBuffer> destination,
                        NSUInteger width, NSUInteger height, const char* what) {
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
  return finish(cb, what);
}

int main(int argc, char** argv) {
  @autoreleasepool {
    const NSUInteger width = argc > 2 ? (NSUInteger)atoi(argv[1]) : 64;
    const NSUInteger height = argc > 2 ? (NSUInteger)atoi(argv[2]) : 64;
    if (width == 0 || height == 0) return fail("a zero width or height");
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!device) return fail("no Metal device");
    printf("metalheap: device \"%s\", unified memory %d\n", device.name.UTF8String, device.hasUnifiedMemory);
    // A Shared heap's texture is bound in the heap's memory on unified memory; on a discrete
    // device it is an image of its own and the heap's bytes are not the image's, which this
    // test would read as stale. The former is the case the range-reduced sync is for.
    if (!device.hasUnifiedMemory) {
      return unsupported("the device has no unified memory, so a Shared heap texture is an image of "
                         "its own and the heap's bytes are not its image");
    }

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
    // The first at 0, the second at a nonzero offset of its own alignment (and of the 256 bytes
    // a heap buffer's offset is a multiple of, since a buffer at the same offset is the probe),
    // and a buffer after them which no command buffer uses.
    const NSUInteger offset0 = 0;
    const NSUInteger offset1 = align_up(sa.size, align > 256 ? align : 256);
    const NSUInteger neighborOffset = align_up(offset1 + sa.size, 256);
    const NSUInteger neighborBytes = 4096;
    NSUInteger heapBytes = align_up(neighborOffset + neighborBytes, 16384);
    // A heap several times the images' size, so a whole-heap sync and an image's sync differ.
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

    id<MTLTexture> texture0 = [heap newTextureWithDescriptor:td offset:offset0];
    id<MTLTexture> texture1 = [heap newTextureWithDescriptor:td offset:offset1];
    if (texture0 == nil || texture1 == nil)
      return unsupported("the device makes no texture in a Shared heap at the offsets asked for");
    // A buffer at each texture's offset is the heap's bytes there: the guest's own pages.
    id<MTLBuffer> probe0 = [heap newBufferWithLength:sa.size options:MTLResourceStorageModeShared offset:offset0];
    id<MTLBuffer> probe1 = [heap newBufferWithLength:sa.size options:MTLResourceStorageModeShared offset:offset1];
    id<MTLBuffer> neighbor = [heap newBufferWithLength:neighborBytes
                                               options:MTLResourceStorageModeShared
                                                offset:neighborOffset];
    if (probe0 == nil || probe1 == nil || neighbor == nil || probe0.contents == NULL ||
        probe1.contents == NULL || neighbor.contents == NULL)
      return unsupported("the device makes no CPU-reachable buffer in a Shared heap");
    if (sa.size < texelBytes) return fail("the heap texture's size is smaller than its image");

    id<MTLCommandQueue> queue = [device newCommandQueue];
    if (queue == nil) return fail("no command queue");
    id<MTLBuffer> upload0 = [device newBufferWithLength:texelBytes options:MTLResourceStorageModeShared];
    id<MTLBuffer> upload1 = [device newBufferWithLength:texelBytes options:MTLResourceStorageModeShared];
    id<MTLBuffer> readback = [device newBufferWithLength:texelBytes options:MTLResourceStorageModeShared];
    if (upload0 == nil || upload1 == nil || readback == nil) return fail("no staging buffers");
    uint32_t* want = malloc(texelBytes);
    uint32_t* neighborWant = malloc(neighborBytes);
    uint8_t* raw0 = malloc(sa.size);
    uint8_t* raw1 = malloc(sa.size);
    uint8_t* changed = malloc(sa.size);
    uint8_t* sentinel = malloc(sa.size);
    if (want == NULL || neighborWant == NULL || raw0 == NULL || raw1 == NULL || changed == NULL ||
        sentinel == NULL)
      return fail("no memory for the expected bytes");

    // The bytes the test starts from: each place its own sentinel, and the neighbor one that no
    // command buffer reaches.
    for (NSUInteger i = 0; i < sa.size / 4; ++i) {
      ((uint32_t*)probe0.contents)[i] = 0xa0a0a0a0u;
      ((uint32_t*)probe1.contents)[i] = 0xb0b0b0b0u;
      ((uint32_t*)sentinel)[i] = 0xa0a0a0a0u;
    }
    fill(neighborWant, neighborBytes / 4, 0x50);
    fill(neighbor.contents, neighborBytes / 4, 0x50);
    int bad = 0;

    // 1. The GPU writes the texture at offset 0; the image reads back, and the heap's bytes at
    //    its place changed away from the sentinel, which no command buffer wrote.
    fill(upload0.contents, words, 0x10);
    fill(want, words, 0x10);
    if (blit_to_texture(queue, upload0, texture0, width, height, "phase 1's blit")) return 1;
    bad += check_texture(texture0, want, width, height, "phase 1: texture 0");
    memcpy(raw0, probe0.contents, sa.size);
    if (differences(raw0, sentinel, sa.size) == 0) {
      printf("metalheap: phase 1: texture 0's heap bytes did not take the GPU's write\n");
      ++bad;
    }
    bad += check_heap_word(probe1, 0xb0b0b0b0u, sa.size / 4, "phase 1: texture 1's heap bytes");
    bad += check_heap_bytes(neighbor, neighborWant, neighborBytes, "phase 1: the neighbor");
    printf("metalheap: phase 1: the GPU's write to texture 0 at offset 0, its image and its heap bytes\n");

    // 2. The GPU writes the texture at the nonzero offset; its image and heap bytes take the
    //    pattern, while the first texture's heap bytes and the neighbor stay as they were.
    fill(upload1.contents, words, 0x20);
    fill(want, words, 0x20);
    if (blit_to_texture(queue, upload1, texture1, width, height, "phase 2's blit")) return 1;
    bad += check_texture(texture1, want, width, height, "phase 2: texture 1");
    memcpy(raw1, probe1.contents, sa.size);
    if (differences(raw1, sentinel, sa.size) == 0) {
      printf("metalheap: phase 2: texture 1's heap bytes did not take the GPU's write\n");
      ++bad;
    }
    bad += check_heap_bytes(probe0, raw0, sa.size, "phase 2: texture 0's heap bytes");
    bad += check_heap_bytes(neighbor, neighborWant, neighborBytes, "phase 2: the neighbor");
    printf("metalheap: phase 2: the GPU's write to texture 1 at offset %lu, its image and its heap bytes\n",
           (unsigned long)offset1);

    // 3. The CPU changes every word of the heap's bytes at offset 0; the GPU's read of the image
    //    changes. Put the bytes back; the GPU's read is the original image exactly, so the
    //    commit's copy-in took every byte of the texture's place.
    fill(want, words, 0x10);
    memcpy(changed, raw0, sa.size);
    for (NSUInteger i = 0; i < sa.size / 4; ++i) ((uint32_t*)changed)[i] ^= 0x01010101u;
    memcpy(probe0.contents, changed, sa.size);
    if (read_texture(queue, texture0, readback, width, height, "phase 3's changed read")) return 1;
    if (differences(readback.contents, want, texelBytes) == 0) {
      printf("metalheap: phase 3: the GPU's read did not change with the CPU's heap bytes\n");
      ++bad;
    }
    memcpy(probe0.contents, raw0, sa.size);
    if (read_texture(queue, texture0, readback, width, height, "phase 3's restored read")) return 1;
    bad += compare("phase 3: the restored image", readback.contents, want, words);
    bad += check_heap_bytes(probe1, raw1, sa.size, "phase 3: texture 1's heap bytes");
    bad += check_heap_bytes(neighbor, neighborWant, neighborBytes, "phase 3: the neighbor");
    printf("metalheap: phase 3: a CPU change of the heap's bytes at offset 0 reached the GPU, and its\n"
           "metalheap: phase 3: restoration read back the original image\n");

    // 4. The same for the texture at the nonzero offset.
    fill(want, words, 0x20);
    memcpy(changed, raw1, sa.size);
    for (NSUInteger i = 0; i < sa.size / 4; ++i) ((uint32_t*)changed)[i] ^= 0x02020202u;
    memcpy(probe1.contents, changed, sa.size);
    if (read_texture(queue, texture1, readback, width, height, "phase 4's changed read")) return 1;
    if (differences(readback.contents, want, texelBytes) == 0) {
      printf("metalheap: phase 4: the GPU's read did not change with the CPU's heap bytes\n");
      ++bad;
    }
    memcpy(probe1.contents, raw1, sa.size);
    if (read_texture(queue, texture1, readback, width, height, "phase 4's restored read")) return 1;
    bad += compare("phase 4: the restored image", readback.contents, want, words);
    bad += check_heap_bytes(probe0, raw0, sa.size, "phase 4: texture 0's heap bytes");
    bad += check_heap_bytes(neighbor, neighborWant, neighborBytes, "phase 4: the neighbor");
    printf("metalheap: phase 4: the same at offset %lu\n", (unsigned long)offset1);

    // 5. A later command buffer writes the first texture again: the second texture's image and
    //    heap bytes stay where the earlier command buffers left them.
    fill(upload0.contents, words, 0x60);
    fill(want, words, 0x60);
    if (blit_to_texture(queue, upload0, texture0, width, height, "phase 5's blit")) return 1;
    bad += check_texture(texture0, want, width, height, "phase 5: texture 0");
    memcpy(raw0, probe0.contents, sa.size);
    if (differences(raw0, sentinel, sa.size) == 0) {
      printf("metalheap: phase 5: texture 0's heap bytes did not take the GPU's write\n");
      ++bad;
    }
    bad += check_heap_bytes(probe1, raw1, sa.size, "phase 5: texture 1's heap bytes");
    fill(want, words, 0x20);
    bad += check_texture(texture1, want, width, height, "phase 5: texture 1");
    bad += check_heap_bytes(neighbor, neighborWant, neighborBytes, "phase 5: the neighbor");
    printf("metalheap: phase 5: a second write to texture 0 leaves texture 1 where it was\n");

    free(want);
    free(neighborWant);
    free(raw0);
    free(raw1);
    free(changed);
    free(sentinel);
    if (bad) return 1;
    printf("done\n");
    return 0;
  }
}