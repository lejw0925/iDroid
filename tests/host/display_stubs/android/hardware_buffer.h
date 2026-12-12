// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

typedef struct AHardwareBuffer AHardwareBuffer;

int AHardwareBuffer_recvHandleFromUnixSocket(int sock, AHardwareBuffer** out);
void AHardwareBuffer_release(AHardwareBuffer* buffer);