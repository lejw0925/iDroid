// SPDX-License-Identifier: GPL-3.0-or-later

// Compare the pixels written by the installed compositor's blur input copy at two dispatch
// shapes. The eight uniform words are supplied by the caller from its own device trace.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { BaseTile = 32, BaseGroup = 20, UniformWords = 8, MaxBatches = 24, MaxDispatches = 24 };

static uint32_t number(const char* arg) {
  char* end;
  unsigned long value = strtoul(arg, &end, 0);
  return end != arg && !*end && value <= UINT32_MAX ? (uint32_t)value : 0;
}

static NSUInteger pitch(NSUInteger width, NSUInteger bytes_per_pixel) {
  return (width * bytes_per_pixel + 255) & ~(NSUInteger)255;
}

static NSUInteger mip_extent(NSUInteger base, NSUInteger level) {
  return MAX((NSUInteger)1, base >> level);
}

static void upload(id<MTLBlitCommandEncoder> blit, id<MTLBuffer> bytes, NSUInteger row_bytes,
                   id<MTLTexture> texture, NSUInteger level, NSUInteger width, NSUInteger height) {
  [blit copyFromBuffer:bytes sourceOffset:0 sourceBytesPerRow:row_bytes
  sourceBytesPerImage:row_bytes * height sourceSize:MTLSizeMake(width, height, 1)
            toTexture:texture destinationSlice:0 destinationLevel:level
    destinationOrigin:MTLOriginMake(0, 0, 0)];
}

static void readback(id<MTLBlitCommandEncoder> blit, id<MTLTexture> texture, NSUInteger level,
                     NSUInteger width, NSUInteger height, id<MTLBuffer> bytes, NSUInteger offset) {
  NSUInteger row_bytes = pitch(width, sizeof(uint32_t));
  [blit copyFromTexture:texture sourceSlice:0 sourceLevel:level sourceOrigin:MTLOriginMake(0, 0, 0)
             sourceSize:MTLSizeMake(width, height, 1) toBuffer:bytes destinationOffset:offset
 destinationBytesPerRow:row_bytes destinationBytesPerImage:row_bytes * height];
}

static BOOL complete(id<MTLCommandBuffer> buffer) {
  [buffer commit];
  [buffer waitUntilCompleted];
  if (buffer.status == MTLCommandBufferStatusCompleted) return YES;
  const char* message = buffer.error.localizedDescription.UTF8String;
  fprintf(stderr, "metalblurcheck: %s\n", message ? message : "command buffer failed");
  return NO;
}

int main(int argc, char** argv) {
  @autoreleasepool {
    if (argc != 8 + UniformWords && argc != 10 + UniformWords) {
      fprintf(stderr, "usage: metalblurcheck IN_W IN_H OUT_W OUT_H MIPS GROUP BLOCK WORD0 .. WORD7 [BATCHES DISPATCHES]\n");
      return 2;
    }
    NSUInteger batches = 1, dispatches = 1;
    if (argc == 10 + UniformWords) {
      batches = number(argv[8 + UniformWords]);
      dispatches = number(argv[9 + UniformWords]);
      if (!batches || batches > MaxBatches || !dispatches || dispatches > MaxDispatches) {
        fprintf(stderr, "metalblurcheck: invalid batch or dispatch count (each must be 1..24)\n");
        return 2;
      }
    }
    NSUInteger in_width = number(argv[1]), in_height = number(argv[2]);
    NSUInteger out_width = number(argv[3]), out_height = number(argv[4]);
    NSUInteger levels = number(argv[5]), group = number(argv[6]), block = number(argv[7]);
    if (!in_width || !in_height || !out_width || !out_height || !levels || !group || !block ||
        in_width > 2048 || in_height > 2048 || out_width > 2048 || out_height > 2048 ||
        levels > 8 || MAX(out_width, out_height) >> (levels - 1) == 0 ||
        group > 32 || block > BaseTile || (block & (block - 1)) != 0) {
      fprintf(stderr, "metalblurcheck: invalid texture or dispatch dimensions\n");
      return 2;
    }
    uint32_t words[UniformWords];
    for (NSUInteger index = 0; index < UniformWords; ++index) {
      char* end;
      unsigned long value = strtoul(argv[index + 8], &end, 0);
      if (end == argv[index + 8] || *end || value > UINT32_MAX) {
        fprintf(stderr, "metalblurcheck: invalid uniform word %lu\n", (unsigned long)index);
        return 2;
      }
      words[index] = (uint32_t)value;
    }

    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    NSURL* url = [NSURL fileURLWithPath:@"/System/Library/Frameworks/QuartzCore.framework/default.metallib"];
    NSError* error = nil;
    id<MTLLibrary> library = [device newLibraryWithURL:url error:&error];
    id<MTLFunction> function = [library newFunctionWithName:@"variable_blur_copy_base_mip_compute"];
    id<MTLComputePipelineState> pipeline = function ? [device newComputePipelineStateWithFunction:function error:&error] : nil;
    id<MTLCommandQueue> queue = [device newCommandQueue];
    if (!pipeline || !queue || group * group > pipeline.maxTotalThreadsPerThreadgroup) {
      fprintf(stderr, "metalblurcheck: could not create pipeline and queue\n");
      return 1;
    }

    MTLTextureDescriptor* input_desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                              width:in_width height:in_height mipmapped:NO];
    input_desc.usage = MTLTextureUsageShaderRead;
    input_desc.storageMode = MTLStorageModePrivate;
    id<MTLTexture> source = [device newTextureWithDescriptor:input_desc];
    MTLTextureDescriptor* output_desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                width:out_width height:out_height mipmapped:YES];
    output_desc.mipmapLevelCount = levels;
    output_desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    output_desc.storageMode = MTLStorageModePrivate;
    id<MTLTexture> outputs[] = {[device newTextureWithDescriptor:output_desc],
                               [device newTextureWithDescriptor:output_desc]};
    NSUInteger in_pitch = pitch(in_width, 8), out_pitch = pitch(out_width, 4);
    id<MTLBuffer> input = [device newBufferWithLength:in_pitch * in_height options:MTLResourceStorageModeShared];
    id<MTLBuffer> initial = [device newBufferWithLength:out_pitch * out_height options:MTLResourceStorageModeShared];
    id<MTLBuffer> uniforms = [device newBufferWithLength:sizeof(words) options:MTLResourceStorageModeShared];
    NSUInteger offsets[8], bytes = 0;
    for (NSUInteger level = 0; level < levels; ++level) {
      offsets[level] = bytes;
      bytes += pitch(mip_extent(out_width, level), 4) * mip_extent(out_height, level);
    }
    id<MTLBuffer> results[] = {[device newBufferWithLength:bytes options:MTLResourceStorageModeShared],
                               [device newBufferWithLength:bytes options:MTLResourceStorageModeShared]};
    if (!source || !outputs[0] || !outputs[1] || !input || !initial || !uniforms || !results[0] || !results[1]) {
      fprintf(stderr, "metalblurcheck: could not allocate textures and buffers\n");
      return 1;
    }

    memcpy(uniforms.contents, words, sizeof(words));
    // Binary16 values in [0.25, 0.5), with a different pattern per channel and opaque alpha.
    for (NSUInteger y = 0; y < in_height; ++y) {
      uint16_t* row = (uint16_t*)((uint8_t*)input.contents + y * in_pitch);
      for (NSUInteger x = 0; x < in_width; ++x) {
        row[x * 4] = 0x3400 | ((x * 37 + y * 11) & 0x3ff);
        row[x * 4 + 1] = 0x3400 | ((x * 17 + y * 29) & 0x3ff);
        row[x * 4 + 2] = 0x3400 | ((x * 43 + y * 7) & 0x3ff);
        row[x * 4 + 3] = 0x3c00;
      }
    }
    const uint8_t sentinel = 0x13;
    memset(initial.contents, sentinel, initial.length);
    id<MTLCommandBuffer> setup = [queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [setup blitCommandEncoder];
    upload(blit, input, in_pitch, source, 0, in_width, in_height);
    for (NSUInteger level = 0; level < levels; ++level) {
      const NSUInteger w = mip_extent(out_width, level), h = mip_extent(out_height, level);
      for (NSUInteger test = 0; test < 2; ++test) {
        upload(blit, initial, pitch(w, 4), outputs[test], level, w, h);
      }
    }
    [blit endEncoding];
    if (!complete(setup)) return 1;

    MTLSize groups = MTLSizeMake((out_width + BaseTile - 1) / BaseTile,
                                (out_height + BaseTile - 1) / BaseTile, 1);
    for (NSUInteger batch = 0; batch < 2 * batches; ++batch) {
      NSUInteger test = batch % 2;
      const NSUInteger side = test ? group : BaseGroup, tile = test ? block : BaseTile;
      id<MTLCommandBuffer> dispatch = [queue commandBuffer];
      for (NSUInteger index = 0; index < dispatches; ++index) {
        id<MTLComputeCommandEncoder> compute = [dispatch computeCommandEncoder];
        [compute setComputePipelineState:pipeline];
        [compute setTexture:source atIndex:0];
        [compute setTexture:outputs[test] atIndex:1];
        [compute setBuffer:uniforms offset:0 atIndex:0];
        [compute setImageblockWidth:tile height:tile];
        [compute dispatchThreadgroups:groups threadsPerThreadgroup:MTLSizeMake(side, side, 1)];
        [compute endEncoding];
      }
      if (!complete(dispatch)) return 1;
      double elapsed = (dispatch.GPUEndTime - dispatch.GPUStartTime) * 1000;
      if (batches == 1 && dispatches == 1) {
        printf("metalblurcheck: group %lux%lu block %lux%lu GPU %.3f ms\n",
               (unsigned long)side, (unsigned long)side, (unsigned long)tile, (unsigned long)tile, elapsed);
      } else {
        printf("metalblurcheck: %s batch %lu, %lu dispatches, GPU %.3f ms/dispatch\n",
               test ? "candidate" : "reference", (unsigned long)(batch / 2 + 1),
               (unsigned long)dispatches, elapsed / dispatches);
      }
    }

    id<MTLCommandBuffer> copy = [queue commandBuffer];
    blit = [copy blitCommandEncoder];
    for (NSUInteger level = 0; level < levels; ++level) {
      const NSUInteger w = mip_extent(out_width, level), h = mip_extent(out_height, level);
      for (NSUInteger test = 0; test < 2; ++test) {
        readback(blit, outputs[test], level, w, h, results[test], offsets[level]);
      }
    }
    [blit endEncoding];
    if (!complete(copy)) return 1;

    const uint32_t fill = UINT32_C(0x13131313);
    NSUInteger changed = 0, mismatched = 0;
    for (NSUInteger level = 0; level < levels; ++level) {
      const NSUInteger w = mip_extent(out_width, level), h = mip_extent(out_height, level);
      const NSUInteger row_bytes = pitch(w, 4);
      NSUInteger writes = 0, differences = 0;
      uint64_t digest = UINT64_C(14695981039346656037);
      for (NSUInteger y = 0; y < h; ++y) {
        NSUInteger offset = offsets[level] + row_bytes * y;
        const uint32_t* reference = (const uint32_t*)((const uint8_t*)results[0].contents + offset);
        const uint32_t* candidate = (const uint32_t*)((const uint8_t*)results[1].contents + offset);
        for (NSUInteger x = 0; x < w; ++x) {
          writes += reference[x] != fill;
          differences += reference[x] != candidate[x];
          digest = (digest ^ reference[x]) * UINT64_C(1099511628211);
        }
      }
      printf("metalblurcheck: mip %lu, %lu changed, %lu mismatched, reference %016llx\n",
             (unsigned long)level, (unsigned long)writes, (unsigned long)differences,
             (unsigned long long)digest);
      changed += writes;
      mismatched += differences;
    }
    if (!changed || mismatched) return 1;
    puts("done");
  }
  return 0;
}
