// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include <stdint.h>

typedef int64_t AVsyncId;
typedef struct AChoreographer AChoreographer;
typedef struct AChoreographerFrameCallbackData AChoreographerFrameCallbackData;
typedef void (*AChoreographer_vsyncCallback)(const AChoreographerFrameCallbackData* data, void* context);

AChoreographer* AChoreographer_getInstance(void);
void AChoreographer_postVsyncCallback(AChoreographer* choreographer, AChoreographer_vsyncCallback callback,
                                      void* data);