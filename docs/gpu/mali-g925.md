# Mali-G925 on the Vivo X200 Pro mini

The tested device is a V2419A with the MT6991 SoC, Android 15, Mali-G925-Immortalis MC12,
and the r49p1 vendor Vulkan driver. The app booted an existing iOS 27.2.1 (24B156)
volume and used the system Vulkan driver. The host opened GPU clients for backboardd,
SpringBoard, and MercuryPosterEx. The Home Screen's app icons rendered.

This driver omits `VK_EXT_robustness2` and several optional shader features. The
runtime enables those features when reported and backs unbound descriptors with
initialized Vulkan resources when the device lacks null descriptors. The fallback
resources have specific image types and formats. A shader that accesses an unbound
slot as an incompatible type or format can still produce undefined results.
The change is based on upstream iDroid pull requests
[#115](https://github.com/tiann/iDroid/pull/115), [#64](https://github.com/tiann/iDroid/pull/64),
and [#94](https://github.com/tiann/iDroid/pull/94).

## Home Screen drag

`gpu/perf/drag.sh home` measures the panel layer's actual presentation timestamps.
The historical measurements below used the final 125 intervals after the same
repeated swipe sequence. The script now samples throughout the sequence.
The previous APK capped its guest at 60 Hz. The new build passed 120 Hz to the
guest on this display. These results compare the two app builds end to end.

| Build | Presented FPS | Median interval | 95th percentile | Longest interval |
| --- | ---: | ---: | ---: | ---: |
| Previous installed APK | 56.5 | 16.6 ms | 33.2 ms | 49.9 ms |
| New build, run 1 | 97.6 | 8.3 ms | 16.6 ms | 25.0 ms |
| New build, run 2 | 89.5 | 8.3 ms | 24.9 ms | 25.0 ms |
| New build, run 3 | 87.9 | 8.3 ms | 16.7 ms | 33.3 ms |

The new build's logs contained no Mali group fatal errors or pipeline refusals
during these runs. The host recorded command buffers above the 8.33 ms budget
during the drags. Results cover this volume and workload.

On the tested build with per-client GPU notifications, polling throughout one
Home Screen drag captured 383 intervals at 88.5 FPS, with a 19.3 ms 95th percentile
and a 91.3 ms maximum. The final 126 intervals of that same drag were 113.2 FPS
with a 24.9 ms maximum. A Settings scroll captured 417 intervals at 99.3 FPS,
with a 16.6 ms 95th percentile and a 33.2 ms maximum.

After 12 seconds of idle, the first second of swipes contained 91 and 102
presents in two runs. A series that followed immediately after the first
run had 110 presents in its first second. All three reached 116 presents in
the third second. Android reported a 120 Hz mode before and after each run.

`gpu/perf/drag.sh home 110` captured 13,126 intervals over 116.6 seconds on the
same build, averaging 112.6 FPS. The 95th-percentile interval was 16.6 ms and
the longest was 91.3 ms. The thermal HAL reported 54.6 °C at the start and
91.8 °C with throttling at the end. The Android crash log was empty for the run.

### After the upstream merge on 2026-12-11

The Vivo test package `dev.idroid.panel.vivolab` was updated in place from
version 214 (`d24e0e9`) to version 252 (`a89c125`) with the same signing
certificate. The new Android app, ikernel, fwprep and GPU host were rebuilt.
The test APK reused the signed guest assets and the wire-3 Metal bundle from
version 214. The prepared iOS volume booted with the vendor Vulkan driver, and
the launchd policy stamp advanced from v8 to v9.

Both measurements used `gpu/perf/drag.sh home 110` and SurfaceFlinger presentation
timestamps at 120 Hz. The runs started at different temperatures.

| Build | Duration | Presented FPS | P95 interval | Longest interval | Intervals ≥100 ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| 214 | 117.3 s | 112.6 | 16.5 ms | 133.2 ms | 1 |
| 252 | 117.1 s | 112.8 | 16.5 ms | 99.9 ms | 0 |

The GPU thermal HAL reported 57.9 °C before the version 214 run and 69.4 °C
before version 252. Version 252 reached 87.5 °C with GPU thermal status 3, and
its Android crash log stayed empty. A single comparison establishes a similar
presentation rate for this workload. Sustained 120 FPS remains open.

On version 252, `scripts/test-gpu.sh` passed triangle and compute readback,
IOSurface readback in both directions, and the 1170×2532 three-attachment
framebuffer fetch test with zero incorrect pixels. All three surface cleanup
contexts and all nine stress contexts closed. Nine guest kernel tests passed
both with the GPU host and without it.

Three traces of five swipe pairs after 12 seconds of idle averaged 109.8–114.0 FPS.
One 74.9 ms interval during the first swipe coincided with a 71 ms gap between
guest swap submissions. The next swap had no measurable queue delay, waited
10 ms for its GPU events, and returned from the host present call in 1 ms.
The two 91 ms intervals in these traces straddled the start of the first swipe
after idle, so they include part of the idle interval. These observations put
the next measurement before the guest submits the swap. The panel was then
restarted with only its normal frame log.

### SpringBoard scheduling during the first swipe

Five runs on version 252 used two 500 ms Home Screen swipes after 12 seconds
of idle. An isolated kernel trace buffer recorded scheduling events against
`CLOCK_MONOTONIC`, the same clock used by the guest swap log. It retained all
recorded events in each capture. The longest presentation gap in the first
swipe, excluding intervals that began before the touch, was 58.3 ms. In the
corresponding 51 ms between guest submissions, SpringBoard's main thread ran
for 46.8 ms, spent 2.4 ms runnable off CPU, and slept for 1.8 ms. The next
swap spent 1 ms in the queue, 9 ms waiting for GPU events, and 1 ms in the
host present call.

Six more runs added 997 Hz Simpleperf sampling of SpringBoard. Three reproduced
submission gaps of 33, 41, and 33 ms. Their main thread CPU times were 22.1,
22.5, and 21.4 ms, with 0.5–1.2 ms runnable off CPU. Locally resolved stack
images included SpringBoardHome in 48 of 65 main thread samples over those
three gaps. The sampling identifies Home Screen work in the critical interval.
The stripped firmware symbols leave the exact expensive call unresolved.
The app was restarted with its original logging settings after capture.

### GPU host diagnostics during sustained swipes

Four runs on version 252 alternated the default GPU host's `-v` with a boot
using only `--surface-ram 1024`, which is also the default arena size.
Display and failure logging remain active in both modes. The CPU counter
covers the measurement command's setup and swipes.

| Host call and command statistics | Presented FPS | P95 interval | GPU host CPU time over 22.7 s |
| --- | ---: | ---: | ---: |
| Enabled, first run | 112.2 | 16.6 ms | 11.89 s |
| Disabled, first run | 113.5 | 8.6 ms | 11.56 s |
| Disabled, second run | 111.1 | 16.6 ms | 12.18 s |
| Enabled, second run | 112.6 | 11.1 ms | 12.13 s |

The runs presented frames for about 17 seconds each. They started at
71.7–75.5 °C and ended at 87.4–92.5 °C with GPU thermal throttling. The
results overlap for both frame rate and CPU time. The phone was returned to
its default GPU host options.

## Upstream v0.5 integration on 2026-12-12

The Vivo test APK version 281 includes upstream `45d4d35`, the
Vivo copy-in bitmap, and the regenerated GPU patch series from `32d53ea`.
The merge includes the Android display buffer-handle retention fix, the
GPU host's record-bounds check, and the Vulkan path for ordered additive
R32Float attachment reads. Both patch series passed
`scripts/test-gpu-patches.sh series`. The R32Float translator test passed.

The local build rebuilt the Android app, ikernel, fwprep, GPU library,
GPU host, and shader compile helper. The iOS Metal bundle, audio driver,
camera provider, and daemons came from the signed upstream v0.5 APK.
Their nine packaged files matched the release byte for byte. The Vivo
test package uses the phone's vendor Vulkan driver. It booted the
existing iOS 24B156 volume with wire version 3. [Upstream iDroid v0.5 release](https://github.com/tiann/iDroid/releases/tag/v0.5)

Five Android Home and reentry cycles kept the same SpringBoard and GPU
host processes. Each cycle recreated the panel layer and presented 90–120
frames during the following swipe and its settling period. Android's
crash buffer stayed empty during boot and the five cycles.

Both builds ran `gpu/perf/drag.sh home 110` for 117.4 seconds. The GPU
reported thermal status 0 before and after both runs. The older build
started at 43.5 °C and version 281 started at 64.6 °C.

| Build | Presented FPS | P95 interval | Longest interval |
| --- | ---: | ---: | ---: |
| 252 with the bitmap | 113.3 | 8.6 ms | 99.8 ms |
| 281 after upstream v0.5 | 113.4 | 8.7 ms | 83.2 ms |

Both swipe runs had empty Android crash logs. The single run of each
build and the different starting temperatures leave any performance
change unresolved.

On the Vivo, triangle and compute readback, IOSurface readback, and all
three rounds of 1170×2532 three-attachment framebuffer fetch passed.
All three surface cleanup contexts and all nine stress contexts closed.
Nine guest regressions passed with and without the GPU host. The five
host tests passed, as did `go vet ./...` and `go test ./...` for fwprep.
The full Metal2Vulkan runtime test run reported 268 passing, 2 ignored,
and the same existing `one_path` failure for the Qualcomm fill check
and SPIR-V dump diagnostics.

## GPU tests on the device

The guest's triangle readback and compute checks passed, as did the IOSurface
GPU-to-CPU and CPU-to-GPU readbacks. The attachment-read test reported zero
wrong pixels for the plain 512×512 pass, the 1170×2532 three-attachment pass over
an IOSurface, and the 256×256 tiled pass with colour 0 reused between rounds.
The stress test completed eight triangle runs, including four in parallel and
one after a guest was killed in flight. The host closed all nine contexts.

## Frame pacing experiments

Six later runs with the original frame queue presented 77.4–108.7 FPS.
The interval median was 8.3–8.4 ms, the 95th percentile was 16.7–25.0 ms, and the
longest interval was 33.4 ms. The GPU host sometimes sent about 120 frames per
second while SurfaceFlinger presented fewer.

A trial with SurfaceControl backpressure presented 91.5–96.2 FPS in the three
warm runs. During boot the host reclaimed 29 images before it received their
releases, so the trial was reverted.

Delaying one release callback by 750 ms during Home Screen drags reproduced the
queue overflow with Android's default SurfaceControl settings. The original
host returned 42 outstanding images to the reader before their releases arrived.
The updated host keeps one reader slot for draining and drops newly acquired
frames with their GPU fences when the app is behind. With the same delay, it
dropped 39 frames and resumed normal delivery after the release callbacks caught up.

An 11-second Simpleperf call graph attributed 13.8–14.7% of the sampled user CPU
time from the GPU host and backboardd to synchronizing guest pages copied for
the GPU. A trial that compared pages before copying reduced the sampled time in
that function to about 1.63 CPU seconds from 1.78–1.84. The matched swipe
medians were 82.4 FPS with the original copy path and 82.7 FPS with the trial.
The original copy path is used in the device build.

The app's synchronous wait for SurfaceControl release fences usually took 5–7 ms
on Vivo, with a 21 ms maximum out of the 2,443 waits of at least 1 ms. The display
link now forwards the release fence to the GPU host so the image reader can
return the buffer asynchronously. Both mixed-version app and host pairs still
displayed and scrolled. Two alternating runs measured 78.0 and 87.0 FPS before
the change and 80.0 and 82.2 FPS after it. The device reached thermal limits in
these runs and the results give no evidence of a presentation-rate gain.

Leaving the panel for the Android Home Screen can remove its SurfaceControl layer
while images are still pending. The app now reports releases after the removal
transaction completes. On Vivo, the GPU host observed one or two pending images
when the layer disappeared, then received their releases while the panel was
still hidden. Returning to the panel resumed presentation.

## Android frame timelines

On Android 13 and later, incoming GPU frames request a vsync callback. The app
uses the earliest available presentation slot whose latch deadline is still at
least 1.8 ms away. It leaves the transaction unscheduled when no unused slot
falls within 30 ms. Android 10–12 submit frames as before.

Four alternating Home Screen drag runs on the same Vivo compared scheduling on
and off in the same build. The display was at 120 Hz. The device stayed below
its thermal-throttling threshold during both runs with frame timelines enabled.

| Frame timelines | Presented FPS | 95th-percentile interval | Longest interval |
| --- | ---: | ---: | ---: |
| Off, run 1 | 101.1 | 16.6 ms | 24.9 ms |
| On, run 1 | 116.8 | 8.4 ms | 16.6 ms |
| On, run 2 | 116.7 | 8.3 ms | 24.9 ms |
| Off, run 2 | 91.5 | 16.6 ms | 25.0 ms |

SurfaceFlinger's buffer-ready-to-present median increased from 11.2–11.8 ms to
14.9–15.4 ms. That interval starts after the GPU finishes the frame and covers
the wait for Android to present it.

In a warmer comparison, a 19 ms lookahead gave 97.8–98.9 FPS and a median
buffer-ready-to-present interval of 8.0–11.0 ms. At 30 ms, it gave 110.7–113.2
FPS and 12.3–15.5 ms. Both settings reached thermal throttling during the drags.

The app built with the 30 ms window then presented 13,278 frames over 121.7 s
of repeated Home Screen swipes at 109.1 FPS. The 95th-percentile interval was
16.6 ms and the longest was 33.2 ms. The Android thermal HAL reported throttling
throughout the run. The panel was still in the foreground at the end, with no
entries during the run in Android's crash log.

### Missed presentation slots during sustained swipes

Three `gpu/perf/drag.sh home 16` runs on the Vivo V2419A used the bitmap build
from `665ed37`, `--log frames,frame-stages`, and Perfetto's
`android.surfaceflinger.frametimeline` data source. SurfaceFlinger latency
history supplied the desired, actual, and ready times. Perfetto's clock
snapshot aligned display frame tokens with the monotonic latency timestamps.
The counts below trim the first and last second of each presentation trace.
A missed slot is an interval of at least two 120 Hz refresh periods when
rounded to the nearest period.

| Run | Guest swaps | Panel transactions in Perfetto | Frames presented | Intervals with a missed slot | Next buffer ready ≥2 ms early and desired time after the missed slot |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 | 1,779 | 1,761 | 1,712 | 87 | 65 |
| 2 | 1,791 | 1,765 | 1,724 | 75 | 49 |
| 3 | 1,800 | 1,772 | 1,710 | 82 | 53 |

In 167 of 244 such intervals, the next displayed buffer was ready at least
2 ms before the first missed slot, and its desired time was later than that
slot. Another 16 buffers were ready less than 2 ms before the slot, and 61
became ready after it. The host present call took at most 2 ms at the 95th
percentile in each trace. Several of the longest 25–33 ms intervals still
coincided with the next buffer becoming ready after the first missed slot.

FrameTimeline marked 60, 59, and 78 panel transactions as dropped in the
three trimmed windows. Display-frame endpoints matched 5,096 of 5,143 compared
latency timestamps within 0.25 ms. The trace processor reported 117–147 dropped
records with negative timestamps per trace. The missed-slot counts come from
the independent SurfaceFlinger latency history. Android crash logs were empty
and measured GPU thermal status was 0 throughout.

Android reports a desired presentation time as the earliest presentation time
for the transaction and waits for its acquire fence. A ready buffer can still
miss an earlier slot when its desired time is later. The trace alone does
not establish that changing this time would have let SurfaceFlinger latch
the buffer at that slot. [Android NDK SurfaceControl reference](https://developer.android.com/ndk/reference/group/native-activity)

Of the 201 intervals that skipped one refresh slot, the next buffer was ready
at least 2 ms before the missed slot in 166 cases. Of the 43 intervals that
skipped two or more slots, the next buffer became ready after the first missed
slot in 40 cases. All 244 matched a presented FrameTimeline row within 0.25 ms.
There was no dropped layer frame associated with a display endpoint within
1 ms of the first missed slot. That check uses the display endpoint, which
can be later than the time at which a layer frame was dropped.

### Frame timeline window and latch margin

An instrumented APK replaced only `libidroidpanel.so` from the `665ed37`
bitmap build. Ten `gpu/perf/drag.sh home 16` runs bracketed the four candidate
settings with the existing 30 ms window and 1.8 ms latch margin. Each
candidate ran twice in reverse order, with the same guest boot and Android
display mode. FPS and presentation intervals cover the full SurfaceFlinger
samples. Buffer-ready-to-present P95 trims the first and last second.

| Setting | Presented FPS | Presentation interval P95 | Buffer-ready-to-present P95 | Selection fallbacks at the window limit |
| --- | ---: | ---: | ---: | ---: |
| 30 ms window, 1.8 ms margin | 113.5, 113.8 | 8.4, 8.5 ms | 21.84, 21.05 ms | 27, 25 |
| 38 ms window | 114.1, 113.8 | 8.5, 8.5 ms | 24.03, 25.83 ms | 6, 10 |
| 46 ms window | 115.4, 113.7 | 8.5, 8.5 ms | 27.49, 23.73 ms | 1, 0 |
| 30 ms window, vsync ID alone | 113.8, 112.6 | 8.5, 11.1 ms | 21.54, 21.53 ms | 33, 32 |
| 30 ms window, 0.5 ms margin | 112.8, 113.0 | 16.5, 13.9 ms | 21.03, 20.96 ms | 20, 26 |

The 38 and 46 ms windows reduced fallbacks at the window limit and raised
buffer-ready-to-present P95 in both repetitions. The 115.4 FPS result at
46 ms fell to 113.7 FPS on repetition. The vsync-ID-only setting omitted
`ASurfaceTransaction_setDesiredPresentTime` for the selected slot. It still
produced gaps with a buffer ready at least 2 ms before the first missed slot
in both runs. The shorter latch margin increased the P95 presentation interval
in both runs. Android's crash buffer was empty for all ten runs and the GPU
thermal status sampled before and after each run was 0. The production APK
keeps the 30 ms window and 1.8 ms margin.

After reinstalling the bitmap APK and verifying its installed SHA-256, a
`gpu/perf/drag.sh home 110` run measured 113.1 FPS over 117.4 seconds. The P95
presentation interval was 11.1 ms and the longest was 91.5 ms. The Android
crash buffer was empty and the before and after thermal samples reported
status 0.

### Direct acquire and latch measurements on Vivo

Three `gpu/perf/drag.sh home 16` runs used a diagnostic build of the bitmap
APK. Only `libidroidpanel.so` differed. The library recorded the chosen
timeline, queried a duplicate of each submitted buffer's acquire fence, and
recorded the latch and present fence from the transaction completion callback.
It kept the 30 ms window and 1.8 ms margin. Android exposes the latch and
present fence through transaction stats. [Android NDK SurfaceControl reference](https://developer.android.com/ndk/reference/group/native-activity)

The analysis trimmed one second from each end and joined display timestamps
to signaled present fences within 0.25 ms. Each run had overlapping latency
history snapshots throughout the trimmed window. The acquire fence was
signaled when queried for 196 of 227 matched gaps. Those 196 timestamps
exactly matched the ready times in SurfaceFlinger latency history.

| Refresh slots skipped | Matched intervals | Next transaction submitted after first missed slot | Next acquire fence signaled ≥2 ms before first missed slot | Next acquire fence signaled after first missed slot | Fence pending at callback |
| --- | ---: | ---: | ---: | ---: | ---: |
| One | 193 | 0 | 166 | 2 | 19 |
| Two or more | 34 | 18 | 2 | 19 | 12 |

The chosen timeline agreed with the reported desired time for all 227 gaps
after accounting for the 1 ms margin in the requested time. For 191 of the
193 one-slot gaps, the chosen slot was later than the missed slot. The median
latch-to-present interval was 9.7 ms for both gap lengths. The longer gaps
included transactions that had yet to reach the app and others whose fence
was still pending at callback. The capture cannot assign a per-frame cause
before the app receives the buffer.

The three runs measured 113.3, 113.7, and 113.1 FPS. Android crash logs were
empty and the before and after GPU thermal samples had status 0. The
diagnostic app was removed by reinstalling the verified bitmap APK.

### Eligibility of missed presentation slots on Vivo

Four Home Screen runs on the NEON camera APK took place in baseline, trial,
trial, baseline order on the same guest boot. Only the panel JNI library was
replaced. For each frame it recorded the cached deadlines, the preceding
reservation, the actual selection and the SurfaceFlinger latch and present
fences. All 300 single-period gaps matched a transaction. The table excludes
the first and last second of each run.

| Scheduling | Presented FPS | P95 interval | Longest interval | Gaps skipping one refresh |
| --- | ---: | ---: | ---: | ---: |
| Baseline 1 | 114.9 | 8.59 ms | 25.0 ms | 78 |
| Trial 1 | 112.7 | 16.63 ms | 25.0 ms | 108 |
| Trial 2 | 116.0 | 8.38 ms | 41.6 ms | 59 |
| Baseline 2 | 116.1 | 8.39 ms | 25.0 ms | 55 |

In 119 of the 133 baseline gaps that skipped one refresh, the app selected a
later slot even though it had the frame and its buffer was ready at least
2 ms before the missed refresh. At the selection point, 57 of those slots
had passed the advertised Android latch deadline, 60 were within the 1.8 ms
margin, one was already reserved, and one was absent from the cached slots.
The advertised deadline was about 10.3 ms before expected presentation.
Android uses that deadline to tell the client when the frame should be ready.
[Android NDK Choreographer reference](https://developer.android.com/ndk/reference/group/choreographer#achoreographerframecallbackdata_getframetimelinedeadlinenanos)

The trial requested the preceding slot by desired presentation time when
it was at least 5 ms ahead, would fill a hole, and followed the previous
reservation. It made those requests 356 and 158 times in the two trimmed
runs. Neither run improved on the corresponding baseline. The trial also
produced a longer worst interval in its second run. The production scheduler
keeps the deadline checks. SpringBoard and the GPU host kept their PIDs and
the Android crash buffer stayed empty in all four runs. Future scheduling
changes need measurements against the advertised latch deadline as well as
the time at which the buffer would appear on the display.

### Guest swap through Android presentation on Vivo

Two short runs on an instrumented version 281 traced sustained Home Screen
swipes and Settings scrolling. The APK kept the version 281 assets and
replaced ikernel, the GPU host, and the panel JNI library for diagnostics.
The Settings icon was at guest coordinates `0.615 0.47`. A screenshot
confirmed the run had opened the Settings app. The two runs presented
113.1 and 111.7 FPS over 17.1 seconds each. The Android crash buffers were
empty, and the GPU thermal status remained 0 in the before and after samples.

The guest process ID and swap ID linked each swap to its host present request.
The control-ring sequence identified the copy acknowledgement. An image was
associated with the request only when its Android queue timestamp was the
only one between that request and the next, and the copy acknowledgement
arrived before the image was sent to the panel. The display-link sequence
then linked the image to the app's transaction. The transaction's present
fence had to match the SurfaceFlinger presentation timestamp within 0.25 ms.
The analysis excluded the first and last second and discarded ambiguous or
incomplete matches. The image timestamp association is a time bracket and
has no Vulkan producer-side frame ID.

| Workload | Refresh slots skipped | Intervals in trimmed trace | Usable matches | App submitted after first missed slot | Guest shared-event wait median | Host request to image timestamp median | Image timestamp to app submit median |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Home Screen | One | 65 | 62 | 0 | 8.28 ms | 0.94 ms | 0.27 ms |
| Home Screen | Two or more | 15 | 15 | 9 | 20.46 ms | 0.69 ms | 0.21 ms |
| Settings | One | 88 | 82 | 0 | 10.59 ms | 1.00 ms | 0.39 ms |
| Settings | Two or more | 7 | 7 | 4 | 15.22 ms | 0.73 ms | 0.23 ms |

For all 13 late submissions, the guest had already dequeued the swap before
the first missed slot. The shared-event wait was still active at that slot in
seven cases. Four crossed the slot between the wait returning and the
Vulkan image timestamp. Two crossed it between that image timestamp and the
app submitting the transaction. The shared-event wait includes GPU work and
the path that reports the event to the caller. These traces do not time the
event's producer, so the GPU execution and notification delays still need to
be measured independently.

Three additional captures per workload started with 12 seconds idle on the
first Home Screen page, the second page, or in Settings. A monotonic kernel
scheduler trace recorded the CPU time of SpringBoard's main thread during the
longest gap between guest swap submissions in the first 480 ms after touch.
These swap gaps and presentation gaps are measured independently within that
window.

| Starting screen | Longest submitted swap gap across the three runs | SpringBoard main thread CPU time in each run's longest swap gap | Longest presentation gap across the three runs |
| --- | ---: | ---: | ---: |
| Home Screen, first page | 13.1–25.5 ms | 7.7–25.3 ms | 33.3–74.9 ms |
| Home Screen, second page | 24.5–26.7 ms | 13.8–16.6 ms | 41.6–49.9 ms |
| Settings | 22.9–28.7 ms | 1.7–2.2 ms | 16.7–25.0 ms |

During one 25.5 ms gap on the first Home Screen page, SpringBoard ran for
25.3 ms. On the second page, the next swap in all three runs also spent
23.6–25.0 ms waiting for its GPU event. Settings showed a later first
presentation after input in these captures, followed by shorter
presentation gaps. The results cover the existing guest layout and firmware,
with opposite swipe directions on the two Home Screen pages.

The original version 281 APK was reinstalled with its previous logging
arguments and verified by SHA-256. With the Settings coordinate override in
`gpu/perf/drag.sh`, the restored build presented 108.5 FPS over 17.0 seconds,
with a 16.6 ms P95 interval and a 50.0 ms maximum. The Android crash buffer
was empty for that run.

### Where the Vivo shared-event wait is spent

Two Home Screen swipe runs and one Settings scroll traced the GPU command
that signalled each display event on version 281. The runs used the same
16-pair gesture sequence and vendor Vulkan driver. Android presented
112.2 and 113.7 FPS on the Home Screen and 113.7 FPS in Settings. The
before and after GPU thermal samples reported status 0, and the Android
crash buffers were empty. One uninstrumented Home Screen run before
installation presented 112.1 FPS.

The trace matched the event port name and value to the display listen
ring, then linked the publisher's shared-event object to the Vulkan
command and its calibrated timestamps. Of 5,353 successful waits in the
trimmed windows, 5,308 had a unique matching ring record and command
completion. This included all 83 waits of at least 12 ms. Every matched
signal was published by its command buffer's completion handler.

| Workload | Waits ≥12 ms | Median wait | Median wait start to GPU end | Median GPU work span | Median GPU end to completion handler | Median ring post start to consumer | Median consumer to wait return |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Home Screen, run 1 | 26 | 19.21 ms | 18.57 ms | 15.32 ms | 0.46 ms | 0.01 ms | 0.09 ms |
| Settings | 31 | 13.89 ms | 13.05 ms | 10.80 ms | 0.55 ms | 0.03 ms | 0.08 ms |
| Home Screen, run 2 | 26 | 18.73 ms | 18.25 ms | 8.25 ms | 0.43 ms | 0.01 ms | 0.08 ms |

The table summarizes each phase independently. The difference between
the command's first and last GPU timestamps includes any GPU-side
waits and work within that range. The interval between Vulkan
submission and that first GPU timestamp exceeded the work span for
20 of the 52 slow Home Screen waits and 3 of the 31 slow Settings waits.
No display-ring post required a retry for these waits.

The Android trace associated 20 of 21 longer presentation gaps whose
next transaction came in after the first missed slot with a Vulkan
producer. In 11 cases, the producer's GPU end timestamp was already
after that slot. In the other nine, it was at most 3.9 ms before the
slot. This separates GPU-side delays from publication and display
delivery, with enough cases in both groups to keep them distinguishable
in future render-pass comparisons.

Two more runs enabled the host's `--trace-draws`. The backboardd queue
sequence, event object, and event value identified the command stream
for all 20 slow Home Screen waits and all 29 slow Settings waits in
those runs. Every matched command stream included at least two
1170×2532 render passes and a `variable_blur_copy_base_mip_compute`
dispatch. The slow Settings streams also used `variable_blur_frag_lph`
and 28 of the 29 had a second copy dispatch. The longest GPU work spans
were 19.72 ms on the Home Screen and 14.53 ms in Settings. The
command-buffer timestamp covers all its passes, so the trace cannot
attribute those spans to an individual draw or dispatch.

After restoring the original version 281 APK and logging arguments, the
device presented 113.4 FPS over 42.7 seconds of Home Screen swipes.
The P95 interval was 8.5 ms and the longest interval was 108.2 ms.
The Android crash buffer was empty.

### Vulkan pass timings during blur

A version 281 diagnostic APK placed Vulkan timestamps before and after each
render encoder and compute dispatch. Render intervals include the encoder's
layout transitions and any attachment copies the runtime inserted. The Vulkan
producer ID and completion time associated the timestamps with every display
event wait of at least 12 ms in three 17-second captures. The timestamps add
GPU commands, so these captures are for attribution. The original APK ran
the same Home Screen swipe sequence at 112.9 FPS before the diagnostics.

| Workload | Waits ≥12 ms | Median before first GPU timestamp | Median GPU span | Median full-size renders | Median compute dispatches |
| --- | ---: | ---: | ---: | ---: | ---: |
| Home Screen 1 | 20 | 1.41 ms | 14.75 ms | 2.98 ms | 11.47 ms |
| Settings | 30 | 1.08 ms | 10.73 ms | 1.63 ms | 8.48 ms |
| Home Screen 2 | 18 | 13.10 ms | 2.42 ms | 2.29 ms | 0.00 ms |

The largest timed dispatch on the Home Screen used 19×28 workgroups for the
blur base-mip copy. Among copies measured in the first capture, its median
was 5.07 ms when the display waited less than 12 ms, and 11.91 ms when it
waited longer. It reached 16.34 ms. In Settings, the first copy's 26×12
dispatch had a 3.00 ms median across shorter waits and 4.91 ms across longer
waits. All 30 longer Settings waits had two copies. Some decoded Home
Screen command streams listed a blur copy with no corresponding timed
compute interval. The timed passes still accounted for nearly all of the
measured GPU span. In the second Home Screen capture, 11 of the 18 long
waits spent more time between submission and the first GPU timestamp than
between the first and last GPU timestamps.

A parallel trace recorded the MediaTek GED frequency events on the host's
monotonic clock. The first Home Screen capture spent 72.9% of the long
producers' GPU time at a reported stack frequency of 338 MHz. On Settings,
the reported 988 MHz stack frequency accounted for 89.5% of the shorter
producers' GPU time and 2.4% of the longer producers' GPU time. The trace
reports a device-wide frequency. It observes changes in GPU load and cannot
attribute a frequency change to the blur dispatch.

The same diagnostic APK was tested with the device's regular 338 MHz stack
floor and a temporary 650 MHz floor. Both settings used the existing
988 MHz ceiling. The effective floor was checked before and after each
capture and against the GED events during it. The second raised-floor Home
Screen attempt reverted early and was excluded.

| Workload | Stack floor | Presented FPS | Waits ≥12 ms | Median larger copy in those waits |
| --- | ---: | ---: | ---: | ---: |
| Home Screen A1 | 338 MHz | 113.2 | 13 | 12.56 ms (6 timed copies) |
| Home Screen B1 | 650 MHz | 113.6 | 11 | 7.63 ms (3 timed copies) |
| Home Screen A2 | 338 MHz | 114.2 | 15 | 12.24 ms (10 timed copies) |
| Settings A1 | 338 MHz | 102.1 | 75 | 5.65 ms (60 timed copies) |
| Settings B1 | 650 MHz | 110.3 | 20 | 4.50 ms (13 timed copies) |
| Settings B2 | 650 MHz | 105.9 | 27 | 4.54 ms (19 timed copies) |
| Settings A2 | 338 MHz | 112.2 | 20 | 5.00 ms (16 timed copies) |

The raised floor shortened these copy outliers, and the presented frame
rates overlapped. The fastest Settings run used the regular floor. One GPU
thermal reading reached 77.8 °C in Settings B2, so the final regular-floor
sample waited for the device to cool. Thermal status remained 0 at the
sample points, and the Android crash buffers were empty. The regular floor
was restored after every run. After reinstalling and verifying the original
version 281 APK, a 42.7-second Home Screen run presented 113.2 FPS. P95 was
8.8 ms, the longest interval was 124.8 ms and the Android crash buffer was
empty.

The existing `metalblur` guest benchmark then ran the base-mip copy in
an isolated GPU host on the restored build. It used two 580×870 RGBA16Float
textures and default uniforms. Each row below is the median of the last
14 of 28 dispatches, with one zero timestamp pair omitted in the first
16×16 run. The workloads ran in the order shown, at the regular GPU floor.

| Metal workgroup size | Median GPU time |
| --- | ---: |
| 32×32 | 12.7 ms |
| 16×16 | 9.2 ms |
| 8×8 | 5.85 ms |
| 16×16 | 3.9 ms |
| 32×32 | 12.7 ms |

The benchmark varies the imageblock dimensions together with the workgroup.
The compositor uses different input and output formats and mip levels.
This timing test completed without comparing pixels. The separate
`metaltri` regression reported zero incorrect pixels or compute output
words on the restored build.

#### Pixel comparison at the compositor's dispatch dimensions

The `metalblurcheck` guest test supplies a patterned RGBA16Float source,
a BGRA8Unorm destination with eight mip levels, and uniforms reconstructed
from the rounded values in a boot trace. It uses the installed QuartzCore
library and initializes the output to a sentinel. It compares every pixel
of each mip with the 20×20 group and 32×32 imageblock reference, and fails
if the reference writes nothing or if any pixel differs. For the 558×224
to 566×232 boot workload, a second reference dispatch matched every pixel.
Two mip levels changed from the sentinel.

Build with `scripts/build-guest.sh`. For this dispatch size, pass the
eight 32-bit uniform words from buffer index 0 of a local `--trace-draws`
capture. Use their hexadecimal bit patterns, including for float values.

```sh
BUNDLE=keep IDROID_TARGET=app scripts/test-gpu.sh /usr/local/bin/metalblurcheck \
  558 224 566 232 8 20 32 "$word0" "$word1" "$word2" "$word3" \
  "$word4" "$word5" "$word6" "$word7"
```

| Workgroup | Imageblock | Mip 4 mismatches | Mip 5 mismatches |
| --- | --- | ---: | ---: |
| 20×20 | 32×32 | 0 | 0 |
| 16×16 | 32×32 | 56 | 28 |
| 10×10 | 32×32 | 224 | 77 |
| 20×20 | 16×16 | 338 | 0 |
| 8×8 | 8×8 | 423 | 99 |

This comparison rules out substituting those smaller sizes in the renderer.
The pixel test uses a deterministic input and a reference on the same
driver. It can check changes to Vulkan translation at fixed Metal dispatch
dimensions.

Append `BATCHES DISPATCHES` to time repeated dispatches through the same
pixel test. The test alternates reference and candidate command buffers,
reports GPU milliseconds per dispatch in each batch, and compares the same
eight mips at the end. For the 19×28 replay, use the uniform words from the
matching dispatch in your trace.

```sh
BUNDLE=keep IDROID_TARGET=app scripts/test-gpu.sh /usr/local/bin/metalblurcheck \
  572 862 580 870 8 20 32 "$word0" "$word1" "$word2" "$word3" \
  "$word4" "$word5" "$word6" "$word7" 3 24
```

The same test also reproduced the Home Screen's 19×28 dispatch with a
572×862 input, a 580×870 output and eight uniform words from a local
capture of that dispatch. Two 20×20 dispatches matched every pixel of all
eight mip levels. Mips 0 and 1 changed 504,600 and 126,150 pixels from
the sentinel respectively. Using 16×16 threads with the same 32×32
imageblock produced 117,504 differences in mip 0 and 54,864 in mip 1.

#### SPIR-V optimization with the original dispatch dimensions

At 20×20 threads and a 32×32 imageblock, `spirv-opt -O` reduced the
specialized shader from 30,480 to 23,744 bytes. Both modules passed
`spirv-val --target-env vulkan1.3`. Each module still had six workgroup
barriers and twelve image fetch instructions.

In an isolated GPU host on the Vivo, a local diagnostic substituted the
optimized shader only after the original matched the saved module byte for
byte. Four runs per variant alternated at the regular GPU floor using the
558×224 input. Both variants wrote the same 609 pixels with the same values
and left the remaining pixels at the sentinel. The timing measurements use
the Metal command buffer's GPU timestamps, with batches divided by 24.

| Measurement | Original | Optimized |
| --- | ---: | ---: |
| Median first single-dispatch buffer | 7.468 ms | 7.119 ms |
| Median single-dispatch buffer after the first two per run | 1.488 ms | 1.889 ms |
| Median first batch, per dispatch | 2.028 ms | 2.008 ms |
| Median batch after the first two per run, per dispatch | 1.434 ms | 1.432 ms |

The later batch medians overlapped across runs (1.410–1.454 ms for the
original and 1.409–1.472 ms for the optimized module). These measurements
are for the smaller boot dispatch. The optimization ran in an isolated
diagnostic host. After restarting the original version 281 APK, a 25.8-second
Home Screen swipe sample measured 112.0 FPS, a 16.5 ms P95 interval and a
108.1 ms maximum. The Android crash log was empty for that sample.

#### Overlap with other command buffers before GPU execution

Seven earlier pass captures at the regular GPU floor contain 40 display
waits of at least 12 ms whose matched command buffer took longer to reach
its first GPU timestamp than to execute. The interval from the end of
submission to the first GPU timestamp had a 14.09 ms median. The union of
other traced command buffers' GPU timestamp intervals covered 95.5–99.8%
of every interval, with 98.8% median coverage. Command buffers tagged with
the same compositor context accounted for more than half of the interval
in 38 of 40 cases. In those cases, the overlapping command buffers' longest
passes were compute dispatches. A 19×28 grid was the largest contributor
in 29 Home Screen waits. A 26×10 or a 26×12 grid did the same in nine
Settings waits. Previously matched display producers on the same guest
queue accounted for at least half in 7 of 40 cases.

The command buffer timestamps include any gaps inside a buffer. This
overlap measures how long previously submitted work was in progress. The
pass durations identify the dominant dispatch in each overlapping buffer.

Two Home Screen and two Settings swipe captures with `cbcommit` and
`cbroute` linked all 6,540 timestamped Vulkan submissions with guest
command buffer IDs to their guest queues and sequence numbers within the
measurement windows. The entries below count compositor submissions that
waited at least 8 ms from the end of submission to the first GPU timestamp.
Each is counted under the guest command buffer with the longest overlap.

| Scene | Delayed submissions | Another buffer on same queue | Earlier part of same buffer | Another compositor queue |
| --- | ---: | ---: | ---: | ---: |
| Home Screen | 94 | 64 | 30 | 0 |
| Settings | 43 | 30 | 4 | 9 |

Every largest overlap on the Home Screen was a buffer containing a 19×28
blur dispatch. In 92 of 94 cases the overlap covered at least half of the
delay. Settings buffers contained 26×10 or 26×12 blur dispatches. The counts
measure submission delay and overlap, independently of display-fence waits.
The traced samples presented 112.2–114.9 FPS. The longest presentation
interval was 116.4 ms and the Android crash log was empty.

#### Removing duplicate barriers in the 19×28 dispatch

The specialized SPIR-V had three identical workgroup acquire-release barriers
in a row, separated only by unconditional branches. A diagnostic removed the
second and third barriers and passed Vulkan 1.3 validation. The runtime
substituted the result only when the original SPIR-V matched byte for byte.
The guest kept the 20×20 workgroup and 32×32 imageblock.

Four runs per variant used the 19×28 replay at the regular GPU frequency floor.
Each run issued six batches of 24 dispatches. Both variants produced the same
630,750 changed pixels at the same coordinates and matched every other pixel
across the eight output mips. GPU thermal status was 0 before and after every
run.

| GPU time per dispatch | Original | With two barriers removed |
| --- | ---: | ---: |
| Median first batch | 6.242 ms | 6.551 ms |
| Median after the first two batches | 5.160 ms | 5.222 ms |
| Range of later medians across runs | 5.131–5.174 ms | 5.134–5.273 ms |

The two variants had overlapping GPU times. Barrier removal stayed in the
isolated diagnostic host.

A second four-run comparison per variant kept all six barriers and requested
`Unroll` on both cooperative slice-write loops. The Vulkan 1.3 validator
accepted the module, and the eight output mips again matched pixel for pixel.
The median GPU time per dispatch after the first two batches was 5.211 ms
with driver-default loop control and 5.214 ms with the unroll hint. The
individual run medians overlapped at 5.144–5.299 ms and 5.183–5.302 ms,
respectively. A driver may ignore this hint, so the run measures the effect
of requesting unrolling on this device.

#### Threadgroup memory initialization in the 19×28 dispatch

The replay keeps the 20×20 workgroup, the 32×32 imageblock, and the original
texture formats. Each run issues six batches of 24 dispatches. Times are
medians per dispatch after discarding the first two batches of each run.
Each comparison uses its own interleaved baseline. Thermal status was 0
throughout the measurements, with the regular 338 MHz GPU stack floor.

| Diagnostic change | Runs per variant | Original | Candidate | Pixel comparison |
| --- | ---: | ---: | ---: | --- |
| Pack half values and combine adjacent workgroup word accesses | 2 | 5.226 ms | 5.390 ms | All eight mips match |
| Reuse texture dimension and mip queries | 3 | 5.200 ms | 5.241 ms | All eight mips match |
| Optimize the original module with `spirv-opt -O` | 2 | 5.207 ms | 5.369 ms | All eight mips match |
| Replace fetch results with constants | 2 | 5.242 ms | 5.316 ms | Computed values change |
| Write constant texels to both mips and remove dead code | 3 | 5.133 ms | 0.267 ms | All 630,750 write coordinates match |
| Remove the workgroup array's null initializer | 2 | 5.199 ms | 0.502 ms | All eight mips match |
| Clear the entire workgroup array in a strided loop, then synchronize | 3 | 5.155 ms | 0.642 ms | All eight mips match |
| Request unrolling of the same clear loop | 2 | 5.244 ms | 0.338 ms | All eight mips match |

The explicit clear gives each invocation a disjoint set of 32-bit words in
the 11,392-byte array. A workgroup barrier with acquire-release semantics
orders the stores before the original shader runs. This preserves the zero
values needed by shaders that read unwritten imageblock cells, including
partial workgroups. The pasted-in SPIR-V was checked with the Vulkan 1.3
validator and ran in an isolated GPU host. Removing the initializer was a
timing control specific to this dispatch. Changing the compiler's code
generation can also affect these timings, so the differences do not assign
an independent cost to each GPU operation. The swipe FPS measurements use
the installed APK and are separate from the replay.

The translator now emits the cooperative clear for kernel arenas that contain an
imageblock. It loads push fields in the entry block, clears the arena, and
synchronizes all Vulkan invocations before the dispatch guards can retire any
of them. The shader cache version was advanced so existing installations build
the new modules.

Three interleaved runs per build used `metalblurcheck` with six batches of
24 dispatches for each output. Discarding the first two batches per output,
the GPU median fell from 5.182 ms to 0.310 ms per dispatch, a 16.7× speedup
for this replay. The run medians were 5.165–5.193 ms and 0.280–0.364 ms,
respectively. Both builds produced identical pixel hashes for all eight
mips and zero pixel mismatches within each run. The host interpreter also
verified zero pixels in cells beyond the edge of a partial Metal workgroup.

#### Presentation on the Vivo test APK

Signed version 282 booted the existing prepared iOS volume with the Mali
Vulkan display. With the usual 338 MHz GPU stack floor, both runs of
`gpu/perf/drag.sh home` measured the panel layer's actual SurfaceFlinger presents.

| APK | Swipe pairs | Duration | Presented FPS | P95 interval | Longest interval |
| --- | ---: | ---: | ---: | ---: | ---: |
| 281 | 20 | 21.4 s | 113.4 | 8.8 ms | 91.5 ms |
| 282 | 20 | 21.4 s | 113.6 | 8.5 ms | 108.0 ms |
| 281 | 110 | 117.4 s | 113.8 | 8.5 ms | 99.7 ms |
| 282 | 110 | 117.2 s | 115.6 | 8.5 ms | 99.8 ms |
| 282, reverse order | 110 | 117.4 s | 115.6 | 8.5 ms | 99.8 ms |
| 281, reverse order | 110 | 117.2 s | 113.4 | 8.6 ms | 91.5 ms |

In the first sustained comparison, intervals of at least 24 ms fell from
122 of 13,352 (0.91%) to 12 of 13,556 (0.09%). In reverse APK order, the
counts were 147 of 13,289 (1.11%) on 281 and 10 of 13,572 (0.07%) on 282.
In both 282 runs, every interval of at least 50 ms began in the first 0.10 s
of the latency history. The longest interval after trimming the first and
last seconds was 33.3 ms in both runs. The GPU sensor
rose from 40.3 to 61.6 °C across the version 281 sustained run and from 47.8
to 68.3 °C across the two version 282 Home Screen runs. Android reported
thermal status 0 at each reading. Version 282 also presented 111.0 FPS over
17.0 seconds of Settings scrolling, with a P95 interval of 16.6 ms and a
longest interval of 133.1 ms. The Android crash buffer was empty during the
version 282 boot and all three swipe runs. SpringBoard and the GPU host kept
their PIDs.

In the reverse-order cycle, Settings presented 115.2 FPS on 282 and 112.9
FPS on 281. Version 282 began that Settings run at 68.5 °C and version 281 at
73.1 °C. Android reported thermal status 0 in both cases. The earlier 111.0
FPS result on 282 and the temperature difference leave the Settings effect
uncertain.

The sustained comparison APKs both had the same local GPU command tracing
arguments. After trimming one second from each end, 879 of the 982 version
282 single-slot gaps showed the next presented buffer ready at least 2 ms
before the first missed slot, with a desired presentation time after that
slot. In 16 of 18 longer gaps, the next presented buffer became ready after
the first missed slot. These comparisons use SurfaceFlinger latency history.

One instrumented 282 Settings run also matched the app's present fences to
the SurfaceFlinger history. It replaced the kernel, GPU host and panel JNI
library with the earlier tracing builds and kept 282's translator and GPU
helper. Of 71 gaps spanning two refresh periods in the trimmed window, the
next displayed transaction was matched and submitted before the first missed
slot in 69. The 124.9 ms gap occurred 9.5 seconds into scrolling. The guest
queued consecutive swaps 126.5 ms apart and the second was 89.2 ms after the
first missed slot. Its shared-event wait was 9.3 ms and the app submitted it
0.2 ms after the Vulkan image became available. Two other gaps of three
periods crossed the missed slot while the guest waited for the shared event.

After removing the local GPU tracing arguments and restoring the signed
282 APK, the sustained Home Screen run presented 115.2 FPS over 117.0 s,
with an 8.5 ms P95, 19 of 13,474 intervals of at least 24 ms, and a
91.5 ms maximum. Settings presented 112.6 FPS over 17.1 s, with an 8.5 ms
P95 and a 149.8 ms maximum. The GPU sensor read 61.3 °C before the Home
Screen run and 76.9 °C before Settings. Android reported thermal status 0,
its crash buffer was empty, and SpringBoard and the GPU host kept their PIDs.

The candidate Android GPU binaries also passed the isolated `metaltri`,
`metalsurf`, and `metalfetch 1170 2532 80 8 3 0 1 1` checks on this phone
with zero readback mismatches. Linux checked 1,952 public shader fixture
cases across 15 profiles. Regenerating the complete shader hash baseline
still requires macOS with `metal-as`.

#### Settings touch and scheduler traces

The signed 282 APK ran with `--log frames,frame-stages`. Each sustained
capture used 22 pairs of 500 ms Android swipes. The trace used the Android
monotonic clock for swipe markers and scheduler events, guest touch enqueue
and swap times, Simpleperf samples, and SurfaceFlinger timestamps. The table
counts presentation intervals entirely within the first and last swipe
markers. The gesture column uses the guest's touch down and up times.

| Run | Duration | Presented FPS | P95 interval | Longest interval | Intervals ≥24 ms | Entirely within a gesture |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 23.2 s | 114.9 | 8.4 ms | 33.3 ms | 13 | 12 |
| 2 | 23.3 s | 114.8 | 8.4 ms | 41.6 ms | 15 | 14 |
| 3 | 23.3 s | 116.1 | 8.4 ms | 25.0 ms | 11 | 8 |

The 41.6 ms interval contained ten touch moves. The guest queued no swaps
for 43 ms across this interval. Its next swap was queued 4.3 ms after the
first missed slot and spent 11 ms waiting for its shared event. SurfaceFlinger
reported that the next presented buffer became ready 18.9 ms after the first
missed slot. During the 43 ms between submissions, the Preferences main
thread ran for 23.2 ms, was runnable for 4.1 ms and slept for 15.8 ms.
SpringBoard's main thread ran for 8.0 ms. Eleven of twelve Preferences
samples included UIKitCore and SwiftUI in their stacks. The samples leave
the specific cost within that guest UI work unresolved.

Replaying the earlier 149.8 ms untraced Settings capture placed its maximum
at the first interval. Its longest later interval was 41.7 ms. The
124.9 ms instrumented capture placed its maximum 9.511 s after the first
present. `gpu/perf/drag.sh` now prints the start offset of the longest
interval when SurfaceFlinger timestamp history is available.

One short trial with an unverified foreground screen had a 274.6 ms gap
and 64 touch moves while the Preferences main thread slept. Ten further
short trials captured the screen
before each first swipe and showed Settings in all ten. Their longest
interval was 58.3 ms, with 14 touch moves during it. The associated
47 ms gap between guest swaps included 24.6 ms of running time and
19.4 ms of sleep on the Preferences main thread. The first trial's
Settings icons were still loading. The Android crash buffer was empty
during the sustained runs and the ten screen-verified short trials.
After restoring the original boot arguments, `gpu/perf/drag.sh settings 16`
measured 111.9 FPS over 16.9 s. The 41.6 ms maximum began 67 ms after the
first recorded present. SpringBoard and the GPU host kept their PIDs and
the Android crash buffer was empty.

#### First Home Screen swipe on version 282

Seven swipe captures started on one of the first two Home Screen pages
after 12 seconds without input. Screenshots confirmed each starting page.
Each capture used a 500 ms swipe toward the other page. The table counts
presentation intervals entirely after touch-down and before touch-up.
The guest table columns measure the longest gap between submissions in
that window and the shared-event wait for its following swap.

| Starting page | Captures | Longest presented interval per capture | Longest gap between submissions per capture | Shared-event wait for the following swap |
| --- | ---: | ---: | ---: | ---: |
| First | 3 | 25.0–66.6 ms | 17–61 ms | 9–12 ms |
| Second | 4 | 41.6–50.0 ms | 33–40 ms | 12–17 ms |

In the first-page capture with 61 ms between submissions, the SpringBoard
main thread ran for 48.0 ms, was runnable for 2.3 ms, and was blocked for
10.7 ms. Sixteen move events were enqueued during the 66.6 ms presentation
interval in that capture. In another first-page capture, a buffer queued
14 ms before touch-down was presented 7.1 ms after touch-down. The 66.6 ms
gap after that presentation therefore began with a buffer queued during
idle. The first presented timestamp after touch alone cannot identify
which buffer reflects the gesture. The Android `screencap` utility aborted
after the seventh swipe. This ended the capture series and the iDroid
processes continued through that swipe.

#### Panel swipe timing after the December upstream merge

Seven panel-link swipes on APK 678 nominally lasting 500 ms reached the guest
in 664–714 ms. Relative sleeps accumulated the Mac's wake-up delay across all
31 moves. Scheduling them against one monotonic start brought four repeat
captures to 504–505 ms. Within their touch windows, presentation ranged from
95.8 to 106.5 FPS with P95 intervals of 16.6–24.9 ms. The changed input timing
makes these captures unsuitable for attributing a rendering speedup.

In the first four scheduler traces, SpringBoard's main thread spent 0.3–1.8 ms
runnable off CPU before the first swap queued. The three longer windows before
that swap were 33–41 ms and included 11–20 ms running and 19–21 ms sleeping.
The follow-up blocked-reason trace did not identify what those sleeps waited
for. The fixed-duration captures put the first post-touch swap at 18–57 ms
and its ready timestamp at 34–74 ms after touch-down. That swap and the first
SurfaceFlinger timestamp are separate observations. Android's crash buffer
had no new entries, and normal boot resumed after the diagnostic capture.
Local traces are in `work/vivo/first-swap/`.

#### Android touch batching on Vivo

A test APK kept version 282's native libraries and replaced only
`classes.dex`. It could call Android's `View.requestUnbufferedDispatch` on
the panel's first down event. On-device toggling allowed the same guest
processes to run both modes in alternating order.

Four pairs using Android's `input swipe` gave 1,908–1,933 guest movement
samples per run with default delivery and 10,735–13,164 with unbuffered
delivery. A second injector paced the moves, but waiting for input delivery
to finish stretched some nominal 500 ms swipes above one second. The final
comparison injected asynchronously and confirmed that all swipes took
500–505 ms. It used 16 swipes per run and two runs per setting at each input
rate. Presented FPS and the longest interval count complete intervals
within touch down and up. Touch delay is the median time from the Android
event timestamp to guest enqueue.

| Injected input rate | Android delivery | Median touch delay | Presented FPS across runs | Longest interval across runs |
| --- | --- | ---: | ---: | ---: |
| 120 Hz | Default | 7 ms | 111.3–112.2 | 66.6 ms |
| 120 Hz | Unbuffered | 1 ms | 112.6–113.1 | 58.3 ms |
| 240 Hz | Default | 8 ms | 114.5–115.5 | 50.0 ms |
| 240 Hz | Unbuffered | 1 ms | 115.3–116.0 | 74.9 ms |

The 240 Hz unbuffered runs both had a 74.9 ms presentation interval.
Android's default path delivered more guest samples from the same injected
stream. At 240 Hz the guest received 2,852–2,854 moves with default
delivery and 1,904 unbuffered. The experiment left default touch delivery
in the release code. SpringBoard and the GPU host kept their PIDs and
the Android crash buffer was empty in the final eight comparison runs.
The original signed APK and its boot arguments were restored and checked.
`gpu/perf/drag.sh home 20` then presented 113.1 FPS over 21.2 seconds with
a 16.6 ms P95 and a 99.9 ms maximum at the start of the frame history.
SpringBoard and the GPU host kept their PIDs and the crash buffer was empty.

#### Matching first-swipe gaps to guest swaps on version 282

Five swipes from each Home Screen page began after 12 seconds of idle.
The page order alternated in pairs, and a panel capture verified the starting
page before each wait. The diagnostic APK kept version 282's Vulkan library
and GPU helper and added logging to the kernel, GPU host and panel JNI library.
SurfaceFlinger present fences, panel buffer sequence numbers and GPU host copy
acknowledgements linked 530 of 556 presents in the sampled windows to guest swaps.

Each second-page swipe had one complete presentation interval above 24 ms
during the touch. In two, the swap entered the queue 15.3–17.1 ms after the
first missed 120 Hz refresh slot. In the other three it arrived 0.6–6.3 ms
before that slot, then waited 14.3–16.8 ms for a shared GPU event.

| Starting page | Complete gaps during the touch | First missed slot passed before the swap entered the queue | Swap entered the queue before the missed slot, GPU event pending at the slot |
| --- | ---: | ---: | ---: |
| First | 3 (25.0–66.6 ms) | 2 | 1 |
| Second | 5 (33.3–49.9 ms) | 2 | 3 |

The five first-page intervals that began before touch-down included part of
the idle period. The first timestamp associated with a swap queued after
touch-down came 27.6–84.2 ms after touch-down on the first page and
47.9–59.1 ms on the second. The Android crash buffer stayed empty and the
GPU host, SpringBoard and backboardd kept their PIDs across all ten swipes.

The second ten-swipe capture also traced shared-event publication and Vulkan
command completion. It matched 524 of 545 presents to guest swaps. On the
second page, three swaps reached the queue before the first missed refresh
and were still waiting for the shared event at that slot. The corresponding
command streams all included an 18×28 `variable_blur_copy_base_mip_compute`
dispatch with a 20×20 workgroup and 32×32 imageblock. Two other gaps in that
capture had swaps that entered the guest queue after the first missed slot.

| Second-page presentation gap | Shared-event wait | Wait start to Vulkan submission return | Submission return to first GPU timestamp | First to last GPU timestamp | GPU end to wait return |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 41.67 ms | 16.54 ms | 2.96 ms | 3.10 ms | 7.56 ms | 2.92 ms |
| 24.95 ms | 14.16 ms | 2.42 ms | 2.25 ms | 8.63 ms | 0.85 ms |
| 33.26 ms | 16.16 ms | 4.42 ms | 2.33 ms | 8.80 ms | 0.60 ms |

Other traced Vulkan work covered 2.16–2.69 ms of those pre-execution
intervals. All seven second-page waits of at least 12 ms in the capture
matched commands containing that 18×28 dispatch. The calibrated timestamps
span the whole Vulkan submission. The available Mali frequency events in
those three swipes began after the commands had finished, so they could not
establish the clock rate during execution. The Android crash buffer stayed
empty and backboardd, SpringBoard and the GPU host kept their PIDs.

`metalblurcheck` then replayed the 18×28 copy with a synthetic 558×862
RGBA16Float input, a 566×870 BGRA8Unorm output and uniforms supplied from the
local trace. The isolated Vivo GPU host alternated the Vulkan libraries from
versions 281 and 282 in 281–282–282–281 order. Each run used six batches of
24 dispatches per output. After discarding the first two batches per output,
the median fell from 4.925 to 0.377 ms per dispatch, a 13.1× improvement for
the isolated copy. All eight mip hashes agreed across builds and all runs
reported zero pixel mismatches. Thermal status stayed at 0 at each reading
and the Android crash buffer was empty. The replay used the existing
cooperative clear in 282. Its speedup measures one dispatch and the swipe
timestamps still include the other passes in the compositor submission.

After reinstalling and verifying the original signed version 282, a
21.4-second Home Screen run presented 113.4 FPS with an 11.1 ms P95 and a
99.8 ms maximum at the start of the captured history. The Android crash
buffer was empty and the guest and GPU host PIDs held through the run.

#### Full-screen compositor pass during the second-page swipe

A further 14 first-swipe captures added Vulkan timestamps around individual
render passes and compute dispatches. The two pages were sampled seven times
each. Screenshots identified the starting page and the traces matched 728 of
783 presents to guest swaps. In all seven second-page swipes, a complete
presentation interval lasted 25.0–41.6 ms. Three swaps missed the first slot
while waiting for their shared GPU events, one entered the queue after the
slot, and three reached the app 1.1–3.7 ms before or 1.1 ms after it, after
the shared event was already ready.

Across the seven second-page touch windows, all nine event waits of at least
12 ms matched a Vulkan submission. Eight had individual pass timings. In
each of those eight, the final 1170×2532 render pass was the longest and
took 4.57–6.27 ms. The GPU timestamps directly captured the 18×28 blur copy
in four of those submissions, at 1.18–1.25 ms each. In the other four,
the decoded guest command included that dispatch, but the matching Vulkan
submission had only render pass timestamps. One measured gap of 33.3 ms
included a 6.17 ms final render pass and a 1.25 ms blur copy at a reported
338 MHz stack clock. The render pass includes the compositor's glass,
icon and luminance draws.

Frequency tracing started before each idle interval and retained all trace
records. The three submissions that crossed the first missed slot while
waiting for a GPU event ran at a reported 338 MHz. All three processes kept
their PIDs and the Android crash buffer was empty in all 14 runs. The
original signed 282 APK and boot arguments were restored after capture.
A 21.5-second Home Screen swipe run on the restored package measured
113.6 FPS with an 8.5 ms P95. Its 99.8 ms longest interval began at the
start of the recorded history. The crash buffer was empty.

#### Temporary GPU frequency floor during second-page swipes

Eight version 282 swipes began on the second Home Screen page after 12 seconds
of idle. The regular 338 MHz stack floor and a temporary 650 MHz floor
alternated in pairs within the same boot. The first screenshot contained
placeholder icons while the compositor was warming up. The other seven
showed the full set of icons. Measurements use complete intervals between
the logged guest touch-down and touch-up. The time to the next present also
includes any buffers queued during the idle window.

| GPU stack floor | Longest interval in each swipe | Swipes with a gap ≥24 ms | Presented FPS during touch |
| --- | --- | ---: | ---: |
| 338 MHz | 41.6, 41.6, 41.6, 58.3 ms | 4 of 4 | 106.6–111.3 |
| 650 MHz | 41.6, 16.7, 41.6, 24.9 ms | 3 of 4 | 109.1–113.6 |

The next present after touch-down arrived after 45.7–47.9 ms at the regular
floor and 47.1–51.0 ms at the raised floor. Two raised-floor swipes still
had a 41.6 ms gap during the gesture. GED reported the 650 MHz stack clock
throughout the first 110 ms of two raised-floor swipes and the first
available samples of the other two. The effective floor was checked before
and after every swipe. The Android crash buffer remained empty and the
regular frequency floor and boot arguments were restored.

#### Comparing one and two Vulkan subpasses on Mali

A diagnostic APK enabled the two-subpass own-inputs render path for the
same single-sample, multiple-colour attachments on Mali as on Adreno. The
original and diagnostic APKs used the same signing certificate and differed
only in `libreims_vgpu.so`. The regular GPU clock floor was in effect. Each
boot captured two second-page swipes after 12 seconds idle, then measured
12 Home Screen swipe pairs. Each first screenshot showed some placeholder
icons. The second showed the completed Home Screen layout.

| Vulkan path | Presented FPS | P95 interval | Longest interval on the second idle-start swipe |
| --- | ---: | ---: | ---: |
| One subpass, run 1 | 112.9 | 8.5 ms | 58.2 ms |
| Two subpasses, run 1 | 114.4 | 8.4 ms | 16.7 ms |
| Two subpasses, run 2 | 112.4 | 16.6 ms | 25.0 ms |
| One subpass, run 2 | 114.0 | 8.4 ms | 49.9 ms |

The idle-start column uses the complete capture with no touch timestamps.
It includes the time between idle frames and the first new frame. The
four short sustained runs had similar presentation rates. Android crash
buffers stayed empty and backboardd, SpringBoard and the GPU host kept
their PIDs within each run. The original APK was restored and verified.

Both Vulkan paths returned zero mismatched pixels over three rounds of the
1170×2532, three-attachment IOSurface framebuffer-fetch test. A combined
`MIXED` + `READ0` case exposed a mistake in `metalfetch`'s expected red
channel. The expected value accumulated across rounds and draws, while the
test's colour-0-only draw replaced red before each fetch. The expected values
now follow those draws and the per-round seed. Both GPU paths also passed
three rounds with red carried across rounds and a separate one-round test
with one resetting draw per cell. Those device tests used the existing test
binary in modes where its old expected values agree with the corrected ones.
The corrected calculation passed a standalone host check. Rebuilding the
full test binary requires the iOS SDK.

#### Two-subpass comparison after the icons load

Four instrumented version 282 boots followed a one/two/two/one-subpass
sequence. Each boot measured five 500 ms swipes from the second Home Screen
page. A screenshot confirmed the loaded icons before each 12-second idle
period. Both APKs used the same signing certificate and differed only in
`libreims_vgpu.so`. The regular GPU frequency floor was in effect. The thermal
HAL reported 46.2–71.0 °C at the start of the swipes and no thermal throttling.

The table uses presentation intervals entirely within each guest touch
window. Trace associations matched 944 of the 990 presents to their guest
swaps.

| Vulkan path | Presented FPS | P95 interval | Longest interval | Swipes with an interval ≥24 ms |
| --- | ---: | ---: | ---: | ---: |
| One subpass, boot 1 | 110.8 | 8.5 ms | 41.6 ms | 5 of 5 |
| Two subpasses, boot 1 | 109.6 | 8.4 ms | 49.9 ms | 5 of 5 |
| Two subpasses, boot 2 | 108.1 | 9.0 ms | 49.9 ms | 5 of 5 |
| One subpass, boot 2 | 107.1 | 16.6 ms | 41.6 ms | 5 of 5 |

The final 1170×2532 pass took a median of 6.00 ms in the one-subpass path
and 5.97 ms in the two-subpass path. These samples are the timed submissions
with a GPU event wait of at least 12 ms in the first 120 ms after touch
down, with 10 and 8 matches respectively. The median whole-submission GPU
spans were 8.50 and 8.61 ms. The first displayed frame from a swap queued
after touch down arrived at a median of 50.8 and 53.0 ms. These timings
support keeping the one-subpass path on this Mali driver. The final pass
and the time before the first new frame remain the main areas to measure.
The Android crash buffer was empty and backboardd, SpringBoard, and the
GPU host kept their PIDs within every boot. After restoring the original
signed APK and boot arguments, 19.2 seconds of Home Screen swipes
presented at 114.1 FPS with an 8.4 ms P95 interval and an empty crash
buffer. The longest interval was 99.9 ms at the start of the captured
history.

#### Discarding pass-local colour attachments on Mali

The full-screen pass in the second-page swipe binds two Memoryless colour
attachments of formats RGBA16Float and R32Float. Both specify `DontCare` for
load and store. The runtime clears those loads for framebuffer fetch and
uses `STORE` so it can reload the attachments if it interrupts rendering.
A diagnostic build kept the clear and used Vulkan `DONT_CARE` for the
store on Memoryless colour attachments with both Metal actions set to
`DontCare`. It kept the ordinary image allocation and logged interruptions
of affected passes. Vulkan permits the driver to discard these pixels
after the render pass. [Vulkan attachment store operations](https://docs.vulkan.org/refpages/latest/refpages/source/VkAttachmentStoreOp.html)

A standalone Vulkan probe created 1170×2532 RGBA16Float and R32Float
colour/input images. Both accepted `TRANSIENT_ATTACHMENT` and bound
successfully to the driver's lazily allocated memory type. Without
transient usage, their supported memory types excluded lazy memory.
The driver advertised no `VK_KHR_performance_query` or pipeline statistics
queries. Perfetto exposed GPU memory accounting, and the MediaTek GED
trace recorded fragment, tiler, and compute load across the GPU. These
samples cannot attribute external-memory writes to the compositor.

One boot per setting completed five 500 ms swipes after the icons loaded and
the display had been idle for 12 seconds. The same signed diagnostic APK
ran both settings, toggled by a GPU host argument. Its SHA-256 is
`2a3dd66b5d9dd19eaf0e1764c16b96031dda0c650ae9e191474f6345df2b1c17`.
A separate attempt with discard enabled stayed on the Apple logo during
the warmup window. Another boot reached the Home Screen with that setting.
The cause of the failed startup is unconfirmed.

| Store operation | Presented FPS during touch | P95 interval | Longest interval | Median final pass in early waits ≥12 ms |
| --- | ---: | ---: | ---: | ---: |
| STORE | 108.1 | 16.6 ms | 58.2 ms | 6.08 ms (4 matched) |
| DONT_CARE | 110.3 | 8.6 ms | 41.6 ms | 5.77 ms (4 matched) |

All ten swipes had an interval of at least 24 ms. The two completed boots
kept their backboardd, SpringBoard and GPU host PIDs and had empty Android
crash logs. The discard trace recorded two eligible attachments on 2,712
full-screen passes and logged zero interruptions of those passes. The
1170×2532 framebuffer-fetch check found zero mismatched pixels across three
rounds per setting with Memoryless scratch attachments and another three
rounds with Private scratch attachments. The log verified that the
discard setting reached only the Memoryless test case. The installed APK
was restored to the original signed 282 package.

An encoder that interrupts and reloads its rendering still needs its scratch
pixels. General use requires preserving them or proving the encoder
completes in a single Vulkan pass.

#### Transient lazy allocation with interleaved Vulkan timing

A standalone Vulkan benchmark on the Vivo rendered at 1170×2532. A seed
draw wrote RGBA16Float and R32Float scratch attachments. A second subpass
read them and drew 60 alpha-blended triangles within 20 icon-sized scissor
rectangles. The fourth mode ended the first pass with `STORE` and opened
another pass with `LOAD` for the same scratch pixels. The other modes kept
both subpasses within one render pass. The benchmark used synthetic shaders
and two subpasses. The 282 Home Screen uses framebuffer fetch within one
subpass for its full-screen compositor pass.

After 12 warmup submissions per mode, each run interleaved six timed
submissions per mode and rotated the order so each mode occupied each
position equally. The table combines four runs with 72 samples per mode
per run. Vulkan timestamps covered the render passes and the dependency
between passes in the interrupted mode. The output transfer occurred after
the second timestamp.

| Scratch attachment mode | Combined median | P95 | Range of run medians |
| --- | ---: | ---: | ---: |
| Ordinary allocation, `STORE` | 0.845 ms | 1.603 ms | 0.550–1.172 ms |
| Ordinary allocation, `DONT_CARE` | 0.473 ms | 1.732 ms | 0.381–0.881 ms |
| `TRANSIENT_ATTACHMENT`, lazy allocation, `DONT_CARE` | 0.473 ms | 1.756 ms | 0.379–0.880 ms |
| Ordinary allocation, split passes with `STORE` and `LOAD` | 0.787 ms | 1.316 ms | 0.570–0.818 ms |

All 16 framebuffer comparisons matched byte for byte. The median fell when
the unbroken pass omitted the scratch stores. With stores omitted, lazy and
ordinary allocation gave the same combined median and their medians stayed
within 0.010 ms in each run. The P95 was higher in both discard modes than
in the ordinary store mode. A runtime change still needs to account for
encoder interruptions and be measured on the translated Home Screen pass.

#### Reusing render-pass objects for interrupted encoders

When barrier or copy work splits an encoder, reopening its Vulkan render
pass with `LOAD` preserves the earlier draws. The candidate cached that
second render-pass object alongside the opening object. It retained the
existing attachment stores and acquired both objects before recording the
pass. A lavapipe test with the Khronos validation layer checked pixel
readback across interruptions on the feedback-loop path.

The Vivo ran two boots per build in baseline, candidate, candidate,
baseline order. The signed candidate APK differed only in
`libreims_vgpu.so` among its installed contents. Each capture began with
the loaded first Home Screen page and used `gpu/perf/drag.sh home 38`.
SurfaceFlinger reported the intervals below.

| Run | Duration | Presented FPS | P95 interval | Longest interval |
| --- | ---: | ---: | ---: | ---: |
| Baseline 1 | 40.5 s | 114.4 | 8.5 ms | 108.2 ms |
| Candidate 1 | 40.6 s | 114.4 | 8.5 ms | 99.8 ms |
| Candidate 2 | 40.5 s | 114.4 | 8.5 ms | 108.2 ms |
| Baseline 2 | 40.6 s | 114.6 | 8.5 ms | 124.8 ms |

All four maxima came from the first recorded interval. With one second
trimmed from each end, the baseline runs presented at 115.4 and 115.1 FPS.
The candidate runs presented at 115.2 and 115.0 FPS. The longest remaining
interval was about 25 ms in every run. All four Android crash logs were empty,
and SpringBoard and the GPU host kept their PIDs during each swipe run. The
release omits the experimental cache.

The Mali patch also used a stale capability field in the viewport bounds and
layered rendering tests, which stopped the Vulkan device tests from compiling.
The corrected series replayed against its pinned base. The viewport,
layered rendering, attachment readback, and render-pass tests passed on
lavapipe with validation enabled.

## App Library vertical scrolling

Signed Vivo APK 283 presented these results with the App Library category grid
open. Each run sent 14 pairs of vertical swipes through the guest panel link,
with 500 ms per swipe and 120 ms between swipes. The display reported a
120 Hz period throughout the third run.

| Run | Duration | Presented FPS | Median interval | P95 interval | Longest interval | GPU temperature |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 17.5 s | 61.4 | 16.6 ms | 25.0 ms | 66.6 ms | 61.2 to 85.9 °C |
| 2 | 17.5 s | 63.6 | 16.6 ms | 25.0 ms | 69.3 ms | 74.0 to 95.0 °C |
| 3, benchmark script | 17.5 s | 61.4 | 16.6 ms | 25.0 ms | 58.2 ms | 54.4 to 85.4 °C |

Open App Library and run `gpu/perf/drag.sh library 14` to repeat the
workload. The test uses guest touch coordinates because the Android swipe
sequence could go back to the Home Screen during a run. The first full
GPU host samples in the cool-start run already reported 60–64 frames per
second. Android's GPU sensor reported thermal severity 3, 4, and 3 at the
end of the three runs.

In the first two runs the GPU host delivered a median of 61.4 and 63.4 frames
per second, with zero reported display drops or release waits across the
17 full samples in each run. The guest logged about 60–66 swaps per second.
The rendering and submission rates account for most of the difference from
the 120 Hz display rate. On the same APK, a separate Home Screen run presented
115.1 FPS with an 8.4 ms P95 interval.

A separate App Library trace measured 377 Vulkan submissions that included
full-screen work. Their median GPU timestamp span was 13.1 ms, with every
sample at or above the 8.33 ms cycle budget. The submissions included
1170×2532, 1216×2560, and 152×322 render passes.

### App Library render-pass timings

A diagnostic APK replaced only `libreims_vgpu.so` and recorded Vulkan
timestamps around render passes and compute dispatches. Four five-pair
captures alternated in Home Screen, App Library, App Library, Home Screen
order. Screenshots recorded the visible workload. Some icons were still
loading in the first Home Screen and first App Library captures. The last
Home Screen run began on the second page and its leftward gesture also
touched the App Library transition. GPU thermal severity was 0 at every
start and end. GPU temperature ranged from 60.6–64.7 °C at the start to
74.2–83.2 °C at the end. The GPU host and guest processes stayed up and the
Android crash log was empty. The original signed APK was reinstalled and
its hash verified afterward.

| Capture | Display-producing guest submissions | Median GPU span | Spans at or above 8.33 ms | Most common render-pass count |
| --- | ---: | ---: | ---: | ---: |
| Home Screen 1 | 610 | 4.4 ms | 10 | 1 |
| App Library 1 | 414 | 10.3 ms | 411 | 16 |
| App Library 2 | 428 | 10.3 ms | 425 | 16 |
| Home Screen 2 | 432 | 7.55 ms | 136 | 13 |

The whole-submission table uses the GPU host's printed duration for
backboardd submissions containing a display-sized pass and a shared-event
signal. For individual timings, the GPU trace linked each guest queue and
sequence to its Vulkan command buffers and required their render-pass sizes
to match the draw log. After trimming 0.5 seconds from each end of the
matched window, this retained 159 and 236 App Library submissions from the
two captures. The most common matched sequence in each capture had 16
render passes. Its 150×320 background downsample took a median 2.38 ms and
2.18 ms respectively, and its longest 1170×2532 render pass took 2.26 ms and
2.29 ms. The next 152×322 blur pass took 0.15 ms and 0.18 ms. The
downsample pass samples a 1216×2560 attachment. Its elapsed GPU time
includes work at the pass boundaries.

Two follow-up captures added a second timestamp pair just before Vulkan
rendering began and just after it ended. In the first capture, all 419
150×320 pairs gave a 2.306 ms median for the complete pass, 2.237 ms within
the rendering interval, and a 0.068 ms median difference. The 81 pairs at
that extent in the second capture gave 2.180 ms, 2.110 ms, and 0.069 ms.
The first capture also linked 221 of those pairs to complete guest
submissions during the active window and found a 2.209 ms median within
rendering. The inside interval includes rendering setup, attachment
operations, draws, and any interruptions recorded within the encoder.
Isolating shader execution requires another measurement. [Vulkan timestamp query semantics](https://docs.vulkan.org/refpages/latest/refpages/source/vkCmdWriteTimestamp2.html)

The GPU sensor reported severity 0 at both ends of both captures, the
Android crash log was empty, and the original signed APK was restored.

### Direct image size queries during sampling

The sampler lowering already has the image before creating a sampled image
with the sampler. The candidate queried the original value for its level-0
size, eliding the subsequent extraction of the same image. In five
RGBA16Float fragment variants from the on-device capture, the candidate
removed 12–28 image extractions per module and retained the original
texture size queries and sample instructions. Applying the Android NDK's
`spirv-opt -O` offline to the direct form reduced those size queries to
two per module. All five offline outputs passed `spirv-val`. The on-device
candidate used the direct form without the offline optimizer.

The paired diagnostic APKs shared the render timestamps and differed only
in the sampling lowering in `libreims_vgpu.so`. Each capture sent five
pairs of vertical swipes. The second sequence reversed the installation
order and warmed the icons before measuring. Some icons were still loading
in the first captures after each install. The displayed mode stayed at
120 Hz. The table trims 0.5 seconds at each end of the presentation window.

| Capture | Presented FPS | P95 interval | Median downsample pass | Median GPU submission |
| --- | ---: | ---: | ---: | ---: |
| Baseline, first sequence 1 | 62.11 | 24.96 ms | 2.476 ms | 10.5 ms |
| Baseline, first sequence 2 | 63.35 | 24.97 ms | 2.405 ms | 10.4 ms |
| Direct query, first sequence 1 | 64.26 | 24.96 ms | 2.412 ms | 10.3 ms |
| Direct query, first sequence 2 | 63.55 | 24.97 ms | 2.109 ms | 10.1 ms |
| Direct query, reversed sequence 1 | 61.39 | 24.98 ms | 2.279 ms | 10.3 ms |
| Direct query, reversed sequence 2 | 62.11 | 24.97 ms | 2.089 ms | 10.1 ms |
| Baseline, reversed sequence 1 | 60.66 | 24.98 ms | 2.355 ms | 10.3 ms |
| Baseline, reversed sequence 2 | 62.56 | 25.00 ms | 2.322 ms | 10.4 ms |

The candidate shortened each matching downsample median by 0.06–0.30 ms.
Presentation rates overlapped and P95 stayed at about 25 ms. The GPU sensor
reported 54.4–64.6 °C at the start and 74.5–87.8 °C at the end. The original
signed APK was restored after the comparison.

### Reusing texture dimensions within a shader

A version 283 diagnostic reused a fixed binding's level-zero texture
dimensions wherever the first query dominated a later sample. The APK
replaced the Vulkan library and its compile helper and started with a fresh
shader cache. Across five same-format fragment variants captured on the Vivo,
each retained its 12–28 samples and used two size queries. Three existing
sampler-coordinate tests passed with the candidate translator.

The candidate ran first, followed by the original sampler lowering with the
same render-pass instrumentation. Each capture sent five pairs of vertical
swipes. The screenshots showed the App Library category grid before and
after every capture. Some icons in the first run after each install were
still loading. The table uses the full sampled presentation interval.

| Capture | Presented FPS | P95 interval | Median downsample pass | Median GPU submission |
| --- | ---: | ---: | ---: | ---: |
| Reuse 1 | 63.8 | 25.0 ms | 2.456 ms | 10.4 ms |
| Reuse 2 | 61.3 | 25.0 ms | 2.303 ms | 10.3 ms |
| Baseline 1 | 62.2 | 25.0 ms | 2.144 ms | 10.1 ms |
| Baseline 2 | 62.2 | 25.0 ms | 2.145 ms | 10.05 ms |

All runs started at GPU thermal severity 0. The first baseline ended at
severity 3 at 86.6 °C. The other three ended at severity 0. The candidate
and baseline presentation rates overlapped. Both candidate GPU submission
medians exceeded the 8.33 ms refresh budget. The Android crash logs were
empty and the signed 283 APK was restored. The shader change stays out of
the production patch series.

### After merging upstream through 40abc64

Signed APK 284 booted the existing iOS volume with the vendor Mali Vulkan
driver and migrated its launch policy to v11. The merge uses the upstream
guarded descriptors and texture write tracking. Local bitmap tracking keeps
upstream's 64-range limit before switching to a bounded bitmap. The app's
release fences and the GPU host's present sequence checks remain active.
Android refused the GPU host's performance hint session.

| Build and workload | Duration | Presented FPS | P95 interval | Longest interval | GPU temperature |
| --- | ---: | ---: | ---: | ---: | ---: |
| 283 App Library | 17.6 s | 61.3 | 25.0 ms | 83.2 ms | 49.3 to 68.1 °C |
| 284 App Library | 17.6 s | 61.6 | 25.0 ms | 183.1 ms | 63.5 to 85.0 °C |
| 284 Home Screen | 19.2 s | 112.9 | 8.5 ms | 99.9 ms | |

Both App Library captures used `gpu/perf/drag.sh library 14` and the
display reported 120 Hz throughout. The 284 App Library capture had one
interval longer than 100 ms, at the start. Discarding 0.5 seconds at both
ends leaves 62.17 FPS and an 86.0 ms longest interval. The GPU ended that
run at thermal severity 3. An earlier build of the merge measured 60.4 FPS
with a 77.6 ms longest interval at severity 0 throughout a separate run.
The builds differed only in the library's source comments and a unit-test
addition. The measured scrolling rates overlap the 283 baseline.

The device passed triangle and compute readback, IOSurface readback, and
1170×2532 three-attachment framebuffer fetch with zero mismatches. Surface
cleanup released all three contexts. Eight stress iterations completed
and all nine contexts closed, including the one stopped during execution.
The guest compositor, SpringBoard, and the GPU host kept their PIDs during
the booted app's scroll and Android Home and reentry checks. The Android
crash log was empty during those checks.

Both patch series replayed from their pinned revisions. The 16 copied-memory
tests passed serially. In the parallel run, one test that reads shared
diagnostic counters observed increments from other tests. Four imageblock
tests, four descriptor-array tests, the Android host tests, the Java torch
state test, and the fwprep Go tests passed. The GPU library, helper, host,
kernel, and APK built on Linux. The unchanged guest GPU bundle and older
camera and installer binaries were reused.

### After merging upstream through c53c65e

Signed APK 288 uses the rebuilt Android kernel, GPU library, compile helper,
GPU host and app with the existing iOS volume and vendor Mali driver. The
upstream changes add XR10 mask blending and a bounded cache for refused
pipeline creates. The GPU patch series keeps the local copied-memory bitmap
and display fence handling. XR10 is exported as patch 0034 after the existing
series, with `SEMANTICS_VERSION` advanced from 2433 to 2434. Both source trees
match their exported patch series.

| Build and workload | Duration | Presented FPS | P95 interval | Longest interval | GPU temperature |
| --- | ---: | ---: | ---: | ---: | ---: |
| 287 App Library | 17.5 s | 61.3 | 25.0 ms | 83.2 ms | 57.7 to 92.8 °C |
| 288 App Library | 17.7 s | 60.6 | 25.0 ms | 91.5 ms | 46.5 to 67.2 °C |
| 288 Home Screen | 19.2 s | 114.2 | 8.5 ms | 99.9 ms | 47.2 to 68.1 °C |

The captures use `gpu/perf/drag.sh library 14` and `home 18`. The display
reported 120 Hz. No capture had an interval of 100 ms or longer. The GPU host
reported zero display drops and waits for release in the full scrolling
samples. The 287 run ended at GPU thermal severity 4. Both 288 runs stayed
at severity 0. These single captures at different temperatures show no
established App Library performance improvement. The 120 FPS target remains
open. Android still refused the GPU host's performance hint session.

Triangle and compute readback passed. Two rounds of 1170×2532 three-attachment
framebuffer fetch each reported zero wrong pixels out of 2,962,440. Three
surface contexts closed and released their blocks. Eight triangle stress
iterations exited successfully, and all nine contexts closed, including
the context killed during execution. The compositor, SpringBoard and GPU
host retained their PIDs across Android Home and reentry. The Android crash
buffer contained no entries during the APK 288 checks.

Two upstream XR10 runtime tests passed on Mali-G925, checking multiplication
and source-over blending at color attachments 0 and 2. The device lacks
`VK_LAYER_KHRONOS_validation`, so these tests used their explicit
`METAL2VULKAN_TEST_UNVALIDATED=1` mode. Their pixel readbacks passed and their
drop counters returned to zero. Validation-layer checking remains unverified.
The fixtures were assembled with host LLVM before running on the device.
All 16 copied-memory tests passed serially. The host tests, fwprep Go tests,
Java torch test and boot-statistics test passed. The guest GPU bundle has
no source or wire-interface changes relative to APK 284 and was reused,
along with existing guest audio, camera, DNS and installer binaries. The
guest camera source and DNS follow-up still need standard iOS SDK builds.

The fresh guest DNS probe resolved Baidu and Bing with both `AF_INET` and
`AF_UNSPEC`. Weather still failed its local request signature with
`AMSFairPlayGetHardwareInfo` error `-42184` and `AMSErrorDomain` code 12.
Saved Beijing, Shanghai and Chongqing locations then failed their dataset
requests. A subsequent temporary boot restored the firmware's `fairplayd.H2`
service. It found no `com_apple_driver_FairPlayIOKit` backend and exited across
four launch attempts. The signing dependency remains unavailable. The saved
launchd cache and logging arguments were restored byte-for-byte after the test.
See the [handoff](../handoff-vivo.md#last-measured-state).

Local logs, APKs and captures are under `work/vivo/upstream-c53c65e/`, with
the Weather trace under `work/vivo/weather/trace-288.log`.

## Display layer updates

The app submits the buffer and fence for each frame. It updates layer geometry
when the frame size or panel rectangle changes and sets opacity and stacking
when it first shows a buffer. Power and fade changes use their own transactions.

During two 11-second Simpleperf measurements per setting, SurfaceFlinger's main
thread used 1.22–1.28 CPU seconds with these changes and 1.56–1.69 CPU seconds
when every buffer carried the full layer state. The measured presentation rates
overlapped at 110.5–112.3 FPS and 107.7–110.9 FPS respectively. The device reached
thermal throttling in all four runs.

## Touch input

Sending the timestamp with the first touch that uses it reduced the panel's
socket writer from 417–493 ms to 380–405 ms of CPU time over an 11-second
Simpleperf window in four alternating Home Screen runs. Every touch sample and
its timestamp still reach the same panel protocol. Presentation rates overlapped.

## IOSurface reuse after a delayed draw

The GPU host releases a compositor surface early only when Vulkan confirms the
draw for that present's control sequence. A texture written through the same
Vulkan queue can be reused once the draw is submitted. A texture also writable
outside that queue waits for GPU completion.

On Vivo, delaying the Android image callbacks by 82 and 45 ms let the previous
host mistake the first callback for the second present's copy. With the exact
sequence check, the same delay left copy confirmations independent of the image
callbacks. A second trial delayed the Vulkan notifications themselves. The
first present returned without a copy after 50 ms. The next present stayed
pending when the late notification arrived and returned only after its own.

After startup settled, a short Home Screen drag measured 118.6 FPS and a
Settings scroll measured 103.1 FPS. Over 121.3 seconds of repeated Home Screen
swipes, the panel averaged 113.0 FPS. The 95th-percentile interval was 16.6 ms
and the longest was 49.8 ms. The Android thermal HAL reported throttling at
the end, and the crash log contained no entries from the test.

To exercise the host's sequence matching without the device, build and run
`gpu/tests/present-copies.cpp` with a C++17 compiler and `-pthread`.

## IOSurface cleanup after guest exit

The host now waits for the GPU context's close before releasing that client's
surface blocks. A guest that exits with a live texture can otherwise have
its last block release refused, since the GPU context still references it.

On Vivo, three consecutive IOSurface guest tests against one host reproduced
three refused releases at successive offsets. With the corrected close order
all three released successfully and reused the same region offset. The
parallel triangle stress test also completed eight runs and closed all nine
contexts, including the guest terminated in flight.

With both the surface cleanup and the framebuffer-fetch change, 116.4 seconds
of Home Screen swipes averaged 112.8 FPS. The 95th-percentile interval was
16.6 ms. The longest interval was 107.8 ms at the start of the trace. Its
buffer became ready 89.9 ms after the previous frame was presented and
was displayed 18.0 ms later. The thermal HAL reported 49.6 °C at the start
and 87.2 °C with throttling at the end. The crash log was empty.

In three follow-up runs, four 500 ms swipes followed 12 seconds without input.
Using Android's input-dispatch trace to anchor each run, the first buffer
transaction after the first down event reached SurfaceFlinger after
24.9–36.8 ms. The first new buffer was presented after 39.7–53.0 ms. The next
presentation was another 49.9–58.1 ms later. Its buffer took 42.1–51.1 ms to
become ready after the preceding presentation, then 1.5–11.1 ms to display.
The longer intervals after the swipes ended included the return to the Home
Screen's idle update cadence.

The `--log frame-stages` trace correlates digitizer enqueue and swap stages
with Android input and SurfaceFlinger timestamps. In three initial captures,
the first touch reached the guest queue 1–14 ms after dispatch. A slow early
swap in each run followed a 34–54 ms gap between guest submissions and spent
another 19–20 ms waiting on the GPU shared event. The host present call then
returned within 1 ms in all three. The gap therefore spans both guest
submission and render completion.

In eight alternating captures, temporarily raising the CPU utilization floor
for SpringBoard and backboardd to 640/1024 narrowed the first presentation
time to 42.9–44.6 ms after touch dispatch. With the default floor it was
23.3–58.0 ms. The largest presentation gaps in the first 150 ms still reached
66.3 ms under both settings. The test restored the default scheduling settings.

## GPU host wakeups

Client call counts wake the GPU host's waiters when the last call of a closing
client returns. Queue removals still wake surface readers waiting on those
queues.

In four alternating 11-second measurements while dragging the Home Screen,
the GPU host used 8.40–8.55 CPU seconds with this change, down from 9.04–9.44.
Its context switches fell from 159,247–174,828 to 124,770–128,094. Actual
presentation rates overlapped at 113.6–114.5 FPS and 113.7–115.0 FPS. All
four runs started below the thermal limit and were throttled by the end.

The updated GPU host completed eight triangle runs, including four in parallel
and one after terminating another guest in flight. It closed all nine contexts.
In a separate continuous swipe test, the panel averaged 113.0 FPS over 121.8
seconds. The 95th-percentile interval was 16.6 ms and the longest was 33.2 ms.
The thermal HAL reported throttling by the end, with no entries from the test
in the Android crash log.

Giving each GPU client its own completion notification further reduced the
host's context switches from 127,559–127,691 to 99,024–103,211 in a second
four-run comparison. Host CPU time fell from 8.56–8.99 to 7.84–8.54 seconds.
Presentation rates ranged from 112.8 to 114.6 FPS across all four runs.

The installed build with per-client notifications averaged 110.6 FPS over
121.7 seconds of continuous Home Screen swipes. The 95th-percentile interval
was 16.6 ms and the longest was 33.2 ms. CPU/GPU temperature went from 83.3 °C
to 95.5 °C, and the thermal HAL reported throttling at the end. The Android
crash log contained no entries from the test.

A repeat starting at 58.3 °C averaged 112.2 FPS over 121.3 seconds, with the
same 16.6 ms 95th-percentile interval and a 33.3 ms maximum. The device ended
at 95.2 °C with throttling. The Android crash log was empty for this run as well.

## In-place attachment read barriers

For two-subpass passes with rasterization-order colour access, the first
subpass orders loads and clears before the drawing subpass. The drawing
subpass and pipelines order earlier fragments before input attachment reads.
The encoder uses those dependencies for the implicit Metal framebuffer-fetch
ordering and still emits barriers requested by the guest. Single-subpass
passes keep the explicit barrier before a first draw that reads in place.

During two Home Screen swipe runs, live counters showed 46,162 and 50,209
in-place reads with one in-pass barrier per read. With this change, the next
two runs showed 45,497 and 47,003 in-place reads and zero in-pass barriers.
The baseline presented 112.8–113.2 FPS and used 8.15–8.85 CPU seconds in
the GPU host during the 11-second CPU sample. The updated build presented
114.1–114.8 FPS and used 8.00–8.23 CPU seconds. Only the GPU library differed
between the APKs.

During 116.6 seconds of continuous Home Screen swipes, the updated build
presented 112.5 FPS, with a 16.6 ms 95th-percentile interval and a 99.6 ms
maximum. The CPU temperature reported by the thermal HAL rose from 48.7 °C
to 89.9 °C and the device throttled. The panel stayed in the foreground
and the Android crash log was empty for the run.

The guest triangle, compute and IOSurface readbacks passed on Vivo. The
framebuffer-fetch checks returned zero wrong pixels for a single attachment,
three attachments with no seeding draw, overlapping tiled draws with colour 0
loaded between passes, interleaved writes to colour 0, and a 30-draw
1168×2528 pass over an IOSurface.

## Shared-buffer copy experiment

A trial library compared 64-byte groups and reused the loaded values to merge
changed bytes. In a synthetic 256-page workload with one changed word per page,
the group scan took 159 ns per page, compared with 418 ns for the existing
scan. With a 16 MiB set of unchanged pages, it took 298 ns per page, compared
with 240 ns for the existing scan.

Only the GPU library differed between the comparison APKs. On the Home Screen,
the two 11-second Simpleperf profiles attributed about 1.85 CPU seconds each
to synchronizing CPU writes into GPU buffers. Short swipe runs measured
111.5–114.1 FPS with the existing implementation and 113.9–114.2 FPS with the
candidate. The candidate averaged 113.5 FPS
over 121.5 seconds of repeated swipes starting at 58.1 °C. Its 95th-percentile
interval was 16.6 ms, its longest was 33.2 ms, and the crash log was empty.
The device ended at 95.0 °C with throttling. The tested build was restored to
the existing copy implementation after the experiment.

Live counters from two GPU host snapshots during a 12.7-second swipe run
showed about 2.11 GB/s of writable-buffer comparisons and 2.47 MB/s of bytes
copied into GPU buffers. The library reported 7.3 ms median and 10.0 ms
99th-percentile GPU time per frame. The decoder was the host library's largest
CPU consumer in the same interval.

A later trial compared each 4 KiB page directly before taking a snapshot of
any changed page, in both synchronization directions. Three baseline runs
presented 113.1–114.6 FPS and used 7.46–8.14 CPU seconds in the GPU host
over 11 seconds. The two trial runs presented 111.0 and 116.0 FPS and used
7.28 and 8.02 CPU seconds. The device was restored to the baseline after the
comparison.

### CPU copy-in and GPU write-back

The GPU host now reports separate writable-buffer scan and time counters for
CPU copy-in and GPU write-back. It publishes each synchronization's counts
together under the statistics lock. To sample a workload, send `SIGUSR1` to
`libgpuhost.so` before and after it and subtract the two snapshots from the
`reims-vgpu: degradation counts` lines in `files/gpu-host.log`. The
`rt-copied-writable-{in,back}-compared-bytes` and
`rt-copied-writable-{in,back}-sync-ns` pairs add up to the corresponding
combined writable counters. The time counters sum elapsed time across threads.
`rt-copied-in-bytes` and `rt-copied-back-bytes` count writes applied.

The comparison used `gpu/perf/drag.sh home 16` on the Vivo, running
the original APK, two runs with only `libreims_vgpu.so` replaced, and
the original APK again. Each run presented frames for about 17 seconds.

| Run | Direction | Compared | Applied | Sync time |
| --- | --- | ---: | ---: | ---: |
| 1 | CPU to GPU | 30.63 GB | 15.18 MB | 3.12 s |
| 1 | GPU to CPU | 4.64 GB | 82 B | 0.70 s |
| 2 | CPU to GPU | 32.55 GB | 14.55 MB | 3.38 s |
| 2 | GPU to CPU | 5.31 GB | 1.37 MB | 0.81 s |

CPU copy-in accounted for 86–87% of the compared bytes and 81–82% of the
measured writable sync time. Roughly 0.05% of the CPU-side bytes scanned were
applied to the GPU copy. The priority is to reduce the CPU-side scanning.
Known blit ranges already limit scans. At the time of this measurement, binding
a shader buffer marked its whole backing copy.

SurfaceFlinger measured 112.0 and 111.9 FPS in the original APK and
111.5 and 112.2 FPS with the new counters. The original runs had a
9.5–13.9 ms P95 interval and the counter runs had a 16.6 ms P95 interval.
The runs overlapped in frame rate and host CPU time, with different starting
temperatures. The Android crash log was empty in all four runs.

The test APK's signature matched the original. The Vivo was restored to the
original version 252 APK after the comparison. Separately, the new library
passed `metaltri`, `metalsurf`, and the 1170×2532 three-attachment
`metalfetch` test through `scripts/test-gpu.sh`, with zero errors in the pixel
and compute readbacks. The 14 copied-buffer and seven diagnostic unit tests
passed on Linux.

### Synchronizing buffer spans in shared slabs

A buffer binding now synchronizes the buffer's own span in the backing copy.
An allocation can contain several buffers, so the span starts at the buffer's
offset in the allocation. Synchronization still rounds out to 4 KiB chunks.
At this stage, texture and heap uses and resources reachable through escaped
GPU addresses covered the whole backing copy.

Two baseline runs bracketed two runs with the span change. All used
`gpu/perf/drag.sh home 16` and the same version 252 APK with only
`libreims_vgpu.so` replaced. GPU temperatures were 51.7–65.1 °C at the start
and 64.9–74.2 °C at the end, with no GPU thermal throttling reported.

| Run | CPU copy-in compared | GPU write-back compared | GPU write-back time | Presented FPS | P95 interval |
| --- | ---: | ---: | ---: | ---: | ---: |
| Baseline 1 | 29.22 GB | 3.89 GB | 622 ms | 112.0 | 8.5 ms |
| Buffer spans 1 | 28.57 GB | 0.89 GB | 164 ms | 111.4 | 16.6 ms |
| Buffer spans 2 | 29.83 GB | 0.96 GB | 190 ms | 112.7 | 8.9 ms |
| Baseline 2 | 28.14 GB | 3.79 GB | 599 ms | 112.5 | 13.9 ms |

GPU write-back compared 76% fewer bytes and took 71% less time on average.
The CPU-to-GPU scan volume and frame rates overlapped. The longest gap with
the change was 158.1 ms between the first two presentations sampled in the
second run. Android recorded no app crashes during the four runs.

On Linux, 20 tests passed, including a pinned-buffer regression with
read-only and writable copies, shader and blit synchronization, Managed
buffers, and escaped addresses. The Vivo passed triangle and compute readback,
IOSurface readback, 1170×2532 framebuffer fetch, and surface cleanup. Eight
triangle runs passed in the stress test, and all nine GPU contexts closed,
including the context that was killed.

With the same build, `gpu/perf/drag.sh home 110` captured 13,234 intervals
over 117.3 seconds at 112.8 FPS. P95 was 16.5 ms and the longest interval
was 99.8 ms. The Android crash log stayed empty. The GPU temperature went
from 54.7 °C to 75.6 °C at the end, with thermal status 0 at both readings.

### Whole-copy scans triggered by textures

The CPU-to-GPU counters now attribute whole-copy comparisons to texture and
heap uses, escaped addresses, or the range-count limit. One cause is counted
per copy and submission. Escaped addresses take precedence over heap uses,
then texture uses, then the range limit.

Two runs with the counters were bracketed by two baseline runs of
`gpu/perf/drag.sh home 16` on the Vivo V2419A. The signing certificate and
the other 35 APK entries matched the installed version 252 buffer-span build.

| Run | CPU copy-in compared | Texture whole-copy comparisons | Presented FPS | P95 interval |
| --- | ---: | ---: | ---: | ---: |
| Baseline 1 | 27.37 GB | — | 112.4 | 16.5 ms |
| Counters 1 | 28.14 GB | 27.52 GB | 111.2 | 16.5 ms |
| Counters 2 | 29.21 GB | 28.62 GB | 113.4 | 8.5 ms |
| Baseline 2 | 28.16 GB | — | 112.1 | 16.6 ms |

Texture use required a whole-copy compare for 97.8–98.0% of scanned bytes.
The heap, escape, and range-limit counters had zero deltas in both instrumented
runs. All four Android crash logs were empty. The 14 copied-memory unit tests
passed on Linux. The counters build is local at
`work/vivo/copied-causes/candidate.apk`, SHA-256
`9d54bd4149e99d3cc7c2919f53ee9c9c01ec4a13be949a890d53015012133204`.

### Synchronizing the rows of buffer-backed textures

Single-level, single-slice 2D textures over a copied buffer now synchronize
only the bytes between their first row and the end of their last row, with
row padding included and the span clamped to the buffer. A view retains its
parent texture's span. Two-plane and tiled textures and textures placed
directly in a heap continue to synchronize the whole copy.

With the same Home Screen workload and signing certificate, the texture-span
build used the same APK entries except for `libreims_vgpu.so`. The two earlier
buffer-span runs give the baseline. GPU thermal status was 0 throughout the
reported readings.

| Run | CPU copy-in compared | CPU copy-in time | Presented FPS | P95 interval |
| --- | ---: | ---: | ---: | ---: |
| Buffer spans 1 | 27.37 GB | 2.77 s | 112.4 | 16.5 ms |
| Buffer spans 2 | 28.16 GB | 2.89 s | 112.1 | 16.6 ms |
| Texture spans 1 | 17.45 GB | 1.91 s | 112.5 | 9.1 ms |
| Texture spans 2 | 18.20 GB | 2.10 s | 112.0 | 16.6 ms |

The short runs averaged 36% fewer CPU-to-GPU comparison bytes and 29% less
copy-in time, with overlapping frame rates. A separate 117.3-second run
presented 113.2 FPS across 13,268 intervals. P95 was 11.0 ms, and the longest
interval was 108.1 ms. That run scanned 117.56 GB and spent 12.55 s in copy-in,
versus 180.23 GB and 17.79 s in the earlier buffer-span run. The texture-span
run started at 46.3 °C and ended at 69.6 °C, so the two runs began at different
temperatures. The range limit accounted for 23.02 GB of whole-copy scans in
the longer texture-span run. The Android crash log was empty in both short
texture-span runs and in the longer run.

Twenty targeted Linux tests passed, including a texture view that reads CPU
writes and writes GPU results to the same two rows after the parent buffer and
texture handles are dropped. Its unrelated first page stayed out of the sync.
The Vivo passed triangle and compute readback, IOSurface readback, 1170×2532
three-attachment framebuffer fetch, surface cleanup, and the nine-context
stress test. Pixel and compute readback reported zero mismatches.

### Coalescing synchronization ranges at 4 KiB

Copied-memory tracking now rounds to 4 KiB and joins adjacent or overlapping
chunks before applying the 16-range limit. Reads and writes keep separate
ranges. Gaps of at least one whole unused chunk still separate ranges.

Two baseline runs bracketed two runs with the change on the same Vivo, using
`gpu/perf/drag.sh home 110`, the same signing certificate, and APKs differing
only in `libreims_vgpu.so`.

| Run | Range-limit comparisons | All CPU copy-in comparisons | CPU copy-in time | Presented FPS | P95 interval |
| --- | ---: | ---: | ---: | ---: | ---: |
| Baseline 1 | 23.11 GB | 116.14 GB | 12.45 s | 113.7 | 8.5 ms |
| Coalesced 1 | 19.24 GB | 115.28 GB | 11.97 s | 113.7 | 8.6 ms |
| Coalesced 2 | 19.26 GB | 116.00 GB | 12.17 s | 113.5 | 8.6 ms |
| Baseline 2 | 27.73 GB | 118.44 GB | 12.19 s | 113.3 | 9.7 ms |

The average volume attributed to the range limit fell 24%. Total scan volume
fell 1.4% and copy-in time fell 2.0% on average, with overlapping frame rates.
The four runs lasted 116.9–117.4 seconds with GPU thermal status 0 at the
recorded readings. There were no presentation gaps of 100 ms or longer and the
Android crash logs were empty. Twenty targeted Linux tests and the five Vivo
GPU regression workloads passed.

### Bitmap for fragmented synchronization ranges

Each copied resource starts with sorted read and write ranges. Either set
can move to a bitmap when it exceeds 16 disjoint ranges. The bitmap records
one bit per 4 KiB chunk and grows only as far as the highest recorded chunk,
up to 16 KiB per set. Uses that require the whole copy and sets beyond that
limit can still use whole-copy synchronization.

Two runs with the bitmap were bracketed by two runs with 4 KiB coalescing
alone. All four used `gpu/perf/drag.sh home 110` on the same Vivo, the same
signing certificate, and APKs differing only in `libreims_vgpu.so`.

| Run | Range-limit comparisons | All CPU copy-in comparisons | CPU copy-in time | Presented FPS | P95 interval |
| --- | ---: | ---: | ---: | ---: | ---: |
| Coalesced 1 | 27.60 GB | 119.99 GB | 12.18 s | 113.3 | 9.2 ms |
| Bitmap 1 | 0 GB | 107.64 GB | 11.51 s | 113.6 | 8.6 ms |
| Bitmap 2 | 0 GB | 108.05 GB | 11.62 s | 113.2 | 11.1 ms |
| Coalesced 2 | 24.16 GB | 119.55 GB | 12.42 s | 113.2 | 10.2 ms |

Both bitmap runs eliminated whole-copy scans attributed to the range limit.
CPU-to-GPU comparison volume fell 10.0% and copy-in time fell 6.0% on average.
All four runs lasted 117.3 seconds. The bitmap runs started at 53.8 and 70.8 °C.
GPU thermal status was 0 at all recorded readings. The Android crash logs
were empty. The longest interval was 108.1 ms with the bitmap and 116.5 ms
with coalescing alone. Presentation rates overlapped.

Twenty-four targeted Linux tests passed, including the new regression for
bitmap word boundaries, overlapping reads and writes, and the fallback
above the bitmap's limit. The Vivo passed triangle and compute readback,
IOSurface readback, 1170×2532 three-attachment framebuffer fetch, and surface
cleanup. Its eight completed stress iterations passed and all nine GPU
contexts closed.

## Importing GPU buffer memory on Android

On the Vivo V2419A with its Android 15 Mali r49p1 driver, Vulkan offers no
`VK_EXT_external_memory_host`, and the kernel has no `/dev/udmabuf`. The
desktop Linux import cannot turn the iDroid region's existing memfd pages
into a Vulkan buffer on this device.

An Android APK running in the `untrusted_app_32` SELinux domain allocated
64 KiB `AHardwareBuffer` BLOBs with `GPU_DATA_BUFFER` and each of the
frequent and infrequent CPU read/write usage pairs. For each BLOB, the CPU
wrote a value under `AHardwareBuffer_lock`, then unlocked it. A Vulkan
transfer copied that value and filled a separate offset. After queue
completion and a second lock, the CPU read both expected values.

For either usage pair, `vkGetAndroidHardwareBufferPropertiesANDROID` returned
memory-type mask `0x2`. The storage/transfer buffer's requirements allowed
`0x3`, leaving only type 1 for the import. Type 1 is device-local, host-visible
and host-cached, without `HOST_COHERENT`. The driver's coherent type 0 is
usable for ordinary Vulkan buffers. The BLOB test relies on Android's lock
and unlock boundaries for CPU access, whereas the guest's Metal shared
buffers expose permanent pointers to the guest.

Allocations from `/dev/dma_heap/{system,system-uncached,mtk_mm,mtk_mm-uncached}`
also imported into type 1 when the same probe ran under `run-as`. A forked
CPU writer and a Vulkan transfer both reached the allocation when CPU access
was bracketed with `DMA_BUF_IOCTL_SYNC`. With the probe launched by the APK,
`system` opened but its allocation ioctl returned `EACCES`. Opening the other
three paths returned `ENOENT`. The Vulkan external-buffer query advertised
DMA-BUF import only for storage and transfer usage.

Any direct-sharing implementation for these imports needs explicit CPU/GPU
cache handoffs and a way to share the Android allocation with the guest in
place of the memfd pages. Keep the existing copied path for permanent guest
mappings until those handoffs can preserve guest reads and writes.
