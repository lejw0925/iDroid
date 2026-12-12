// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include <stdint.h>

#include <android/choreographer.h>
#include <android/hardware_buffer.h>
#include <android/native_window.h>

typedef struct ASurfaceControl ASurfaceControl;
typedef struct ASurfaceTransaction ASurfaceTransaction;
typedef struct ASurfaceTransactionStats ASurfaceTransactionStats;

typedef struct ARect {
  int32_t left;
  int32_t top;
  int32_t right;
  int32_t bottom;
} ARect;

typedef void (*ASurfaceTransaction_OnComplete)(void* context, ASurfaceTransactionStats* stats);
typedef void (*ASurfaceTransaction_OnBufferRelease)(void* context, int fence);

enum {
  ASURFACE_TRANSACTION_VISIBILITY_HIDE = 0,
  ASURFACE_TRANSACTION_VISIBILITY_SHOW = 1,
};

enum {
  ASURFACE_TRANSACTION_TRANSPARENCY_TRANSPARENT = 0,
  ASURFACE_TRANSACTION_TRANSPARENCY_TRANSLUCENT = 1,
  ASURFACE_TRANSACTION_TRANSPARENCY_OPAQUE = 2,
};

enum {
  ANATIVEWINDOW_TRANSFORM_IDENTITY = 0,
};

ASurfaceControl* ASurfaceControl_createFromWindow(ANativeWindow* window, const char* debug_name);
void ASurfaceControl_release(ASurfaceControl* control);

ASurfaceTransaction* ASurfaceTransaction_create(void);
void ASurfaceTransaction_delete(ASurfaceTransaction* transaction);
void ASurfaceTransaction_apply(ASurfaceTransaction* transaction);
void ASurfaceTransaction_reparent(ASurfaceTransaction* transaction, ASurfaceControl* control,
                                  ASurfaceControl* new_parent);
void ASurfaceTransaction_setVisibility(ASurfaceTransaction* transaction, ASurfaceControl* control,
                                       int8_t visibility);
void ASurfaceTransaction_setBufferAlpha(ASurfaceTransaction* transaction, ASurfaceControl* control, float alpha);
void ASurfaceTransaction_setZOrder(ASurfaceTransaction* transaction, ASurfaceControl* control, int32_t z_order);
void ASurfaceTransaction_setGeometry(ASurfaceTransaction* transaction, ASurfaceControl* control,
                                     const ARect* source, const ARect* destination, int32_t transform);
void ASurfaceTransaction_setBuffer(ASurfaceTransaction* transaction, ASurfaceControl* control,
                                   AHardwareBuffer* buffer, int fence);
void ASurfaceTransaction_setBufferTransparency(ASurfaceTransaction* transaction, ASurfaceControl* control,
                                               int8_t transparency);
void ASurfaceTransaction_setOnComplete(ASurfaceTransaction* transaction, void* context,
                                       ASurfaceTransaction_OnComplete on_complete);
void ASurfaceTransaction_setDesiredPresentTime(ASurfaceTransaction* transaction, int64_t desired_present_time);
void ASurfaceTransaction_setFrameRate(ASurfaceTransaction* transaction, ASurfaceControl* control, float frame_rate,
                                      int8_t compatibility);
void ASurfaceTransaction_setFrameRateWithChangeStrategy(ASurfaceTransaction* transaction, ASurfaceControl* control,
                                                        float frame_rate, int8_t compatibility,
                                                        int8_t change_frame_rate_strategy);
void ASurfaceTransaction_setFrameTimeline(ASurfaceTransaction* transaction, AVsyncId vsync_id);

int ASurfaceTransactionStats_getPreviousReleaseFenceFd(ASurfaceTransactionStats* stats,
                                                       ASurfaceControl* control);