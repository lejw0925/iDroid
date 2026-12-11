// SPDX-License-Identifier: GPL-3.0-or-later

// 24B156's libSMC stops enumeration on the SMC status for a missing key.
#include <mach/mach.h>
#include <stdint.h>
#include <stdio.h>

// iOS clients use these IOKit entry points, whose headers are private on iOS.
extern void *IOServiceMatching(const char *name);
extern mach_port_t IOServiceGetMatchingService(mach_port_t main_port,
                                               void *matching);
extern kern_return_t IOServiceOpen(mach_port_t service, task_port_t task,
                                   uint32_t type, mach_port_t *connection);
extern kern_return_t IOServiceClose(mach_port_t connection);
extern kern_return_t IOObjectRelease(mach_port_t object);
extern kern_return_t IOConnectCallStructMethod(mach_port_t connection,
                                               uint32_t selector,
                                               const void *input,
                                               size_t input_size, void *output,
                                               size_t *output_size);

static int missing_key(mach_port_t connection, size_t size, uint8_t operation,
                       uint8_t status) {
  uint8_t input[168] = {0}, output[168];
  size_t output_size = size;
  input[0x2a] = operation;
  return IOConnectCallStructMethod(connection, 2, input, size, output,
                                   &output_size) == 0 &&
         output_size == size && output[0x28] == status;
}

static int test_client(mach_port_t service, uint32_t type, size_t size) {
  mach_port_t connection;
  if (IOServiceOpen(service, mach_task_self(), type, &connection))
    return 0;
  size_t no_output = 0;
  int ok = IOConnectCallStructMethod(connection, 0, NULL, 0, NULL,
                                     &no_output) == 0 &&
           missing_key(connection, size, 8, 0xb8) && missing_key(connection, size, 9, 0x84);
  no_output = 0;
  if (IOConnectCallStructMethod(connection, 1, NULL, 0, NULL, &no_output))
    ok = 0;
  if (IOServiceClose(connection))
    ok = 0;
  return ok;
}

int main(void) {
  mach_port_t service = IOServiceGetMatchingService(
      MACH_PORT_NULL, IOServiceMatching("AppleSMC"));
  if (service == MACH_PORT_NULL) {
    puts("FAILED: AppleSMC service missing");
    return 1;
  }
  int modern = test_client(service, 0, 168);
  int legacy = test_client(service, 1, 80);
  IOObjectRelease(service);
  if (!modern)
    puts("FAILED: 168-byte client");
  if (!legacy)
    puts("FAILED: 80-byte client");
  if (modern && legacy)
    puts("done");
  return !(modern && legacy);
}
