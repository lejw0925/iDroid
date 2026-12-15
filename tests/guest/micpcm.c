// SPDX-License-Identifier: GPL-3.0-or-later

#include "../../guest/audio/idroid_audio.c"

static void check(bool passed, const char* message) {
  if (!passed) {
    fprintf(stderr, "micpcm: %s\n", message);
    _Exit(1);
  }
}

static UInt32 devices(AudioServerPlugInDriverRef driver, AudioObjectID list[kDeviceCount]) {
  const AudioObjectPropertyAddress address = {
      kAudioPlugInPropertyDeviceList, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
  UInt32 bytes = 0;
  check((*driver)->GetPropertyData(driver, kObjPlugIn, getpid(), &address, 0, NULL,
                                  kDeviceCount * sizeof *list, &bytes, list) == kAudioHardwareNoError,
        "could not read the device list");
  return bytes / sizeof *list;
}

int main(void) {
  AudioServerPlugInDriverRef driver = IDroidAudio_Create(NULL, kAudioServerPlugInTypeUUID);
  check(driver != NULL, "could not create the audio driver");
  AudioObjectID list[kDeviceCount];
  check(devices(driver, list) == 2, "input device exposed before endpoints are available");

  int pcm[2], demand[2];
  check(pipe(pcm) == 0 && pipe(demand) == 0, "could not create synthetic audio pipes");
  check(fcntl(pcm[0], F_SETFL, O_NONBLOCK) == 0 &&
        fcntl(demand[0], F_SETFL, O_NONBLOCK) == 0 &&
        fcntl(demand[1], F_SETFL, O_NONBLOCK) == 0, "could not make the pipes nonblocking");
  gMic = pcm[0];
  check(devices(driver, list) == 2, "input device exposed without a demand endpoint");
  gDemand = demand[1];
  check(devices(driver, list) == 3 && list[2] == kObjInput, "input device missing from the device list");

  const int16_t stale[] = {1024, 1024};
  check(write(pcm[1], stale, sizeof stale) == sizeof stale, "could not stage stale samples");
  check((*driver)->StartIO(driver, kObjInput, 1) == kAudioHardwareNoError, "could not start input IO");
  const int16_t fresh[] = {91, 91, -225, -225};
  check(write(pcm[1], fresh, sizeof fresh) == sizeof fresh, "could not stage fresh samples");
  int16_t samples[] = {1, 1, 1, 1, 1, 1, 1, 1};
  const AudioServerPlugInIOCycleInfo cycle = {0};
  check((*driver)->DoIOOperation(driver, kObjInput, kObjMic, 1, kAudioServerPlugInIOOperationReadInput,
                                 4, &cycle, samples, NULL) == kAudioHardwareNoError, "input IO failed");
  const int16_t expected[] = {91, 91, -225, -225, 0, 0, 0, 0};
  check(memcmp(samples, expected, sizeof samples) == 0, "input did not return fresh PCM with a silent tail");
  char request = 0;
  check(read(demand[0], &request, 1) == 1 && request == 'R', "input did not request capture");
  check((*driver)->StopIO(driver, kObjInput, 1) == kAudioHardwareNoError, "could not stop input IO");
  close(pcm[0]);
  close(pcm[1]);
  close(demand[0]);
  close(demand[1]);
  puts("done");
  return 0;
}
