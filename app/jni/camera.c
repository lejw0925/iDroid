// SPDX-License-Identifier: GPL-3.0-or-later

// Copy Camera2's YUV planes into the NV12 stream. The guest takes the Y plane
// followed by interleaved Cb and Cr. A 180 degree rotation reverses the samples
// within each plane, preserving the order of the two bytes in a CbCr pair.
#include <arm_neon.h>
#include <jni.h>
#include <stdint.h>
#include <string.h>

struct Plane {
  const uint8_t* data;
  int row_stride;
  int pixel_stride;
};

static struct Plane plane(JNIEnv* env, jobject buffer, int start, int end,
                          int row_stride, int pixel_stride, int width, int height) {
  const uint8_t* data = (*env)->GetDirectBufferAddress(env, buffer);
  jlong capacity = (*env)->GetDirectBufferCapacity(env, buffer);
  int64_t row_bytes = (int64_t)(width - 1) * pixel_stride + 1;
  int64_t bytes = (int64_t)(height - 1) * row_stride + row_bytes;
  if (!data || start < 0 || end < start || end > capacity ||
      (pixel_stride != 1 && pixel_stride != 2) ||
      row_stride < row_bytes || bytes > end - start)
    return (struct Plane){0};
  return (struct Plane){data + start, row_stride, pixel_stride};
}

static uint8x16_t reverse(uint8x16_t samples) {
  samples = vrev64q_u8(samples);
  return vextq_u8(samples, samples, 8);
}

static uint8x16_t load(const uint8_t* data, int pixel_stride) {
  return pixel_stride == 1 ? vld1q_u8(data) : vld2q_u8(data).val[0];
}

static void copy_luma(uint8_t* dst, struct Plane luma, int width, int height, int rotate) {
  for (int y = 0; y < height; ++y) {
    const uint8_t* src = luma.data + (size_t)y * luma.row_stride;
    uint8_t* row = dst + (size_t)(rotate ? height - 1 - y : y) * width;
    if (!rotate) {
      memcpy(row, src, width);
      continue;
    }
    int x = 0;
    for (; x + 16 <= width; x += 16)
      vst1q_u8(row + width - x - 16, reverse(vld1q_u8(src + x)));
    for (; x < width; ++x)
      row[width - 1 - x] = src[x];
  }
}

static void copy_chroma(uint8_t* dst, struct Plane cb, struct Plane cr,
                        int width, int height, int rotate) {
  // A wide stride-2 load reads one byte after its last sample. The buffer's
  // last row may end at that sample, so leave that block for scalar reads.
  int vector_end = width - (cb.pixel_stride == 2 || cr.pixel_stride == 2);
  for (int y = 0; y < height; ++y) {
    const uint8_t* u = cb.data + (size_t)y * cb.row_stride;
    const uint8_t* v = cr.data + (size_t)y * cr.row_stride;
    uint8_t* row = dst + (size_t)(rotate ? height - 1 - y : y) * width * 2;
    int x = 0;
    for (; x + 16 <= vector_end; x += 16) {
      uint8x16x2_t samples = {{load(u + x * cb.pixel_stride, cb.pixel_stride),
                               load(v + x * cr.pixel_stride, cr.pixel_stride)}};
      if (rotate) {
        samples.val[0] = reverse(samples.val[0]);
        samples.val[1] = reverse(samples.val[1]);
      }
      vst2q_u8(row + (rotate ? width - x - 16 : x) * 2, samples);
    }
    for (; x < width; ++x) {
      int at = (rotate ? width - 1 - x : x) * 2;
      row[at] = u[x * cb.pixel_stride];
      row[at + 1] = v[x * cr.pixel_stride];
    }
  }
}

JNIEXPORT jboolean JNICALL Java_dev_idroid_panel_CameraLink_copyNv12(
    JNIEnv* env, jclass clazz, jbyteArray frame, jint offset, jint width, jint height,
    jboolean rotate, jobject y, jint y_start, jint y_end, jint y_row,
    jobject u, jint u_start, jint u_end, jint u_row, jint u_pixel,
    jobject v, jint v_start, jint v_end, jint v_row, jint v_pixel) {
  (void)clazz;
  if (width < 2 || height < 2 || ((width | height) & 1) || offset < 0)
    return JNI_FALSE;
  int64_t pixels = (int64_t)width * height;
  if (offset + pixels + pixels / 2 > (*env)->GetArrayLength(env, frame))
    return JNI_FALSE;
  struct Plane luma = plane(env, y, y_start, y_end, y_row, 1, width, height);
  struct Plane cb = plane(env, u, u_start, u_end, u_row, u_pixel, width / 2, height / 2);
  struct Plane cr = plane(env, v, v_start, v_end, v_row, v_pixel, width / 2, height / 2);
  if (!luma.data || !cb.data || !cr.data)
    return JNI_FALSE;

  uint8_t* data = (*env)->GetPrimitiveArrayCritical(env, frame, NULL);
  if (!data) return JNI_FALSE;
  copy_luma(data + offset, luma, width, height, rotate);
  copy_chroma(data + offset + pixels, cb, cr, width / 2, height / 2, rotate);
  (*env)->ReleasePrimitiveArrayCritical(env, frame, data, 0);
  return JNI_TRUE;
}
