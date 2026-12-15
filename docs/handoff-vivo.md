# iDroid Vivo handoff

Updated 2026-12-13. The Vivo is running signed test APK 288 with upstream through `c53c65e`, DNS PR #651 and the launchd socket ownership fix. The existing iOS volume boots with the vendor Mali Vulkan driver and launch policy v12. The Android kernel, GPU library, helper, host and app were rebuilt on Linux. The unchanged guest GPU bundle and existing iOS audio, camera, DNS and installer binaries were reused. The guest camera source and the DNS follow-up still need standard iOS SDK builds.

## Objective


## 2026-12-15 merged-main rebuild and Vivo verification

The local `main` was advanced through upstream `1e1cfea` and the Vivo GPU patches were rebased onto the upstream series. Upstream had added patches with numbers that collided with the local Vivo patches; `gpu/patches/metal2vulkan` is now a clean 50-patch sequence and `gpu/patches/reims-vgpu` a clean 31-patch sequence (`scripts/gpu-sources.sh` reports both working copies match). The fragmented-range bitmap patch was adapted to upstream's chunk-run tracking, and the pre-draw restart patch was reconciled with upstream's deferred inline `Pass::begin`. The Vivo baseline/interaction scripts and frame-timing fixes are in commit `63d6352`.

Build toolchain used on this Mac: `ANDROID_HOME=$HOME/Library/Android/sdk`, `ANDROID_NDK=$PWD/.tower/worktrees/wt-2/work/ndk/android-ndk-r29` (the SDK's `ndk/29.0.14206865` directory is only an installer stub), `JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"`, and `PATH="$HOME/.cargo/bin:$JAVA_HOME/bin:$ANDROID_HOME/platform-tools:$PATH"`. `scripts/build-gpu.sh lib bundle host` needs `ANDROID_NDK` set to the r29 path. All components were rebuilt from commit `cd12af9` (ikernel, GPU library/bundle/host, location/DNS/camera/audio/installer daemons, guest tests, host and Android fwprep), producing version `0.8-156-gcd12af9` (667), `build/apk/idroid.apk`, SHA-256 `e4123aeea777a191e3866a8e694e95c0253741be42010a41a1e6ccd7473344d5`.

The installed official v0.7.1 APK (versionCode 426, certificate `dbd0325a…`) could not be updated by a locally signed build. It was uninstalled with `pm uninstall -k` and this build was installed as `dev.idroid.panel` with the local debug certificate (`89b0abf7…`). Android assigned the new app UID `u0_a349` and cleared the retained old-UID data directory, so the prepared firmware was re-extracted into the new app data directory from the verified `/data/local/tmp/idroid-firmware-backup/24B156-prepared.tar` (SHA-256 check OK) and the boot-preference archive, with `files/setup-by-script` written to skip the first-run guide. The app is now a locally signed debug build; do not uninstall it without preserving data, and keep its certificate for future updates. The Android location permission was granted on first launch.

On the rooted Vivo (V2419A, Android 15, vendor Mali-G925 Vulkan driver), the rebuilt app boots to the iOS 27.2.1 Chinese Home Screen with 218–223 guest processes alive, the new `idroid-location`/`idroid-dns`/`idroid-installd` daemons installed, launchd policy `p1-2-v17`, and the `CAEnableDeepFramebuffer = false` preference present. `scripts/test-gpu.sh /usr/local/bin/metaltri` exited 0. Guest self-tests `foundation`, `network`, `location`, `bootfixes`, and `persona` all printed `done`; `hello` ran and printed from iOS libSystem. The Android crash buffer contained no fatal/tombstone or iDroid process entries, and the app remained in the foreground with 223 guest processes running.

Initial presentation baseline (8 Home Screen swipe pairs through Android input, 120 Hz panel): 112.7 FPS over 8.6 s, 8.3 ms median, 8.4 ms P95, 99.9 ms longest interval at the start, 0 intervals ≥ 100 ms, 9 intervals ≥ 24 ms; the GPU host presented about 120 frames per second. Settings scroll (6 repeats, includes the Settings launch at the start): 100.5 FPS over 6.3 s, 8.3 ms median, 16.6 ms P95, 233.0 ms longest interval at +0.058 s, 3 intervals ≥ 100 ms, 12 intervals ≥ 24 ms. These confirm the rebuilt stack is functional and comparable to the previous 113–115 FPS baseline; sustained 120 FPS, app switching, scene transitions and blur remain open.

Continue improving iDroid on the rooted Vivo V2419A. The requested targets are a usable iOS 27.2.1 environment with complete GPU support, no observed crashes or stalls in the tested workflows, a 100× performance improvement over the starting build, and stable 120 FPS presentation.

The objective is still open. The sustained measurements so far fall short of 120 FPS, and the isolated GPU timing gains have yet to establish a 100× improvement over the starting build.

## 2026-12-15 upstream PR 1941 integration

Integrated Watcharapong Namsaeng's upstream PR #1941 (metal2vulkan patches 0051-0055) on top of the Vivo patch series: traced passes name their bound pipelines, two-plane sampling computes Metal's nearest texel only for nearest samplers and addresses it inside that branch, and extended-range decode/pixel scaling run only where the slot word asks for them (with the decode built inside its branch). The metal2vulkan series is now 55 patches; `SEMANTICS_VERSION` is 2439. The runtime-source validation test passed, and the GPU library/host/APK were rebuilt and installed in place over the same debug certificate (UID 10349 and the firmware data were preserved). APK version `0.8-158-g19fca65` (669), SHA-256 `e9d2c8f8c19088a77b8ab63ca25986b8a40e5db8a09ea11ca7aeef221a34d5e5`.

On the Vivo, the updated app boots to the Home Screen, shows the same wallpaper/icons as before (two-plane rendering intact), keeps ~150 guest processes alive, and `scripts/test-gpu.sh /usr/local/bin/metaltri` exits 0 with an empty Android crash buffer for iDroid entries. Home Screen swipe baseline: 117.4 FPS over 21.3 s (2499 intervals), 8.3 ms median, 8.4 ms P95, 16.6 ms P99, 91.5 ms longest interval at the start, 0 intervals ≥ 100 ms, 5 intervals ≥ 24 ms; short 8-pair run 116.0 FPS versus 112.7 FPS before the PR. Settings scroll over 6.5 s: 102.5 FPS, 16.6 ms P95, 232.8 ms longest at +0.258 s, 2 intervals ≥ 100 ms (100.5 FPS and 3 intervals ≥ 100 ms before). Sustained 120 FPS and the transition/blur tails remain open.

## 2026-12-15 Apple Account services and device identity

Integrated upstream PR #1627's on-demand account daemon restoration (adapted to the local launchd policy as `p1-2-v18`, adding `com.apple.imagent` for `com.apple.hsa-authentication-server`), upstream PR #1729 (usermanagerd UID 501 personal persona string), and upstream PR #797 (`IOPlatformExpertDevice` serial number, `--serial`, downward IORegistryEntrySearchCFProperty), resolving their conflicts with the local launchd job preservation and app changes. The IOKit host test and the full fwprep test suite pass. APK version `0.8-163-g96c3bde` (674), SHA-256 `9f12cdfc099fd86d340acfe1fdc41cb490e4620b59ffc34fbdc53808074d50f2`.

While tracing sign-in, the device tree's static `/chosen` properties were found to carry zeroes for `chip-id`, `unique-chip-id` and `board-id` (not marked as placeholders), so MobileGestalt reported `ChipID 0`, `UniqueChipID 0`, `BoardId 0` and `UniqueDeviceID 00000000-0000000000000000`. `fwprep` now fills zero `/chosen` identity values from the template and invalidates MobileGestalt's cached plist when rewriting the registry; registry stamps are now `8` (phone), `3` (iPad) and `3.3` (watch). On the Vivo, MobileGestalt now reports `ChipID` 33040 (`0x8110`), `UniqueChipID` 7365887390543728 (`0x001A2B3C4D5E6F70`), `UniqueDeviceID` `00008110-001A2B3C4D5E6F70`, `BoardId` 14, and `SerialNumber` `F2LXJ0NN0D27`.

On the Vivo with Wi-Fi connected, Settings > Apple Account now opens the sign-in page (the former silent Continue / "connect to the internet" paths are gone), and manual sign-in accepts the account identifier and shows the password prompt. A real-account attempt still ends in "验证失败 / 发生未知错误". Tracing `akd`, `adid`, `appleaccountd`, `identityservicesd`, `imagent`, `mobileactivationd`, `Preferences`, `appstored`, `cdpd`, `cloudd`, `apsd` with `--log trap,missing` and `OS_ACTIVITY_DT_MODE=1` shows the failure chain:

- `AKAuthenticationError -7018` wraps `AKAnisetteError -8001` → `-8004` → `AKUnderlyingADIErrors -43004`; `ADIGetIDMSRouting failed! Error: -45059`; `ADIProvisioningStart succeeded!` then `ADIProvisioningEnd failed. Error: -43004`; `Provisioning failed. No Anisette for you today!` and `SRP authentication with server failed!`.
- `adid` logs its ADI state path `/private/var/containers/Data/System/A058933C-8226-496C-ABC5-780503F957A4/Library/adi.pb` with status 0 and error `0xffff5002` (-45054); that file does not exist in the Data volume. `adid` does not create it here.
- `DeviceIdentity` fails to create its reference key: `SecKeyCreateRandomKey` `-26276` "Failed to generate keypair" with `CryptoTokenKit -2 "LAContext.externalizedContext failed"`; `MobileActivation` returns "Failed to create reference key" / "Failed to get attestations data".
- `Failed to determine FairPlay device type` (Code 655), IOKit matches for `com_apple_driver_FairPlayIOKit` return 0, and `fairplayd.H2` remains disabled because the FairPlayIOKit/SEP backend is absent. Creating the missing `activation_records` directory did not change the failure and was reverted.

Without tracing arguments, the normal boot still reaches the Home Screen (verified by screenshot), keeps ~166 guest processes alive and has an empty Android crash buffer for iDroid entries. Apple Account sign-in therefore remains blocked below launchd labels: ADI/anisette provisioning and SEP/FairPlay device attestation need an emulated FairPlayIOKit/SEP identity or a provisioned ADI profile, followed by a new sign-in test.

## 2026-12-15 Mali runtime patch bundle from PRs 1832, 1833 and 1835

Replaced the local imageblock-only clear with upstream PR 1832's kernel-wide cooperative threadgroup zeroing (`0055`), integrated PR 1833's in-place colour read store (`0056`, the Today View black-speck fix on Mali-G925), and integrated PR 1835's three vertex/fragment overlap patches (`0057`–`0059`) measured by their author on the same Vivo X200 Pro mini / Mali-G925. PR 1834 duplicates the extended-range decode branch already implemented by PR 1941's `0054` and was skipped. The metal2vulkan series is now 60 patches; `SEMANTICS_VERSION` is 2440, `ARTIFACT_FORMAT_VERSION` 629, and the runtime source hash was re-pinned. APK version `0.8-165-gdea609f` (676), SHA-256 `356bd221e8cc97017e1ed48b3dcf2ea8624c31228865b9f8ca0127b81c79081e`.

On the Vivo, the Home Screen boots with the rebuilt GPU library, `metaltri` exits 0, the context stress script completed its runs including the killed-context case, and the Android crash buffer had no iDroid entries with 183 guest processes alive. Presentation measurements: Home Screen swipe (20 repeats) 117.2 FPS over 21.3 s, 8.3 ms median, 8.4 ms P95, 16.6 ms P99, 99.9 ms max, 0 intervals ≥100 ms, 8 intervals ≥24 ms; Settings scroll 110.5 FPS over 6.3 s, 13.9 ms P95, 116.5 ms max, 1 interval ≥100 ms (was 102.5 FPS / 16.6 ms P95 / 2 intervals ≥100 ms with PR 1941 alone); App Library scroll 55.7 FPS over 11.3 s, 16.7 ms median, 33.3 ms P95, 4 intervals ≥24 ms; Today View scroll 51.3 FPS over 5.0 s, 16.6 ms median, 41.6 ms P95, 224.7 ms max, 2 intervals ≥100 ms; Control Center open/close 56.9 FPS over 4.3 s, 8.3 ms median, 33.3 ms P95, 507.8 ms max, 4 intervals ≥100 ms, while `gpu-host` measured about 7.8 ms of GPU work per command buffer and about 733 compute encoders per second during the sequence. These are short single captures; 120 FPS presentation in Today View/Control Center/App Library and transition tails remain open.

## 2026-12-15 display commit deadline (upstream PR 1857)

Adapted PianoEthan's [PR #1857](https://github.com/tiann/iDroid/pull/1857), commit `3c9de1574cfe9bd732533f51923171bdac77c6e4`. Each paced display transaction now records its absolute commit deadline. A later frame consumes that existing budget, capped by the interaction's end. A frame arriving after the deadline proceeds immediately. The callback ticket still isolates late commits, and MOVE/matched-rate lift preserve the pending transaction.

`tests/host/displaypacetest.c` runs the real display implementation with controlled clock, wait and transaction boundaries. On the Vivo, the old source failed the slow-frame assertion; the fixed source passed. It also checks early arrival, interaction cutoff, MOVE/lift, late callback isolation, pacing cancellation and queued frame/control-packet handling. `scripts/test-host.sh` builds and runs this Android-only test alongside the existing host suite, which passed on the Vivo. `scripts/build-apk.sh` built version `0.8-166-gcb1fe2a-dirty` (677), SHA-256 `cc48b036ea2492016bcd850053e6c7b25c4803418691f034a201089d8b9b0a50`. Of the packaged libraries and assets, only `libidroidpanel.so` differs from APK 676. It was installed with `adb install -r`.

These captures use SurfaceFlinger presentation timestamps with GPU tracing disabled. Home Screen uses `drag.sh home 20`, Settings `settings 8`, and App Library `library 14`. The first Home Screen baseline overlapped host tests; the table uses the subsequent isolated baseline.

| Workload | APK | Duration | FPS | P95 | P99 | Maximum | Intervals ≥24 ms |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Home Screen | 676 | 21.3 s | 117.7 | 8.4 ms | 16.6 ms | 99.9 ms | 3 |
| Home Screen | 677 | 21.3 s | 117.3 | 8.4 ms | 16.6 ms | 108.2 ms | 4 |
| Settings | 676 | 8.4 s | 111.0 | 16.6 ms | 25.0 ms | 41.6 ms | 16 |
| Settings | 677 | 8.6 s | 111.9 | 8.5 ms | 16.7 ms | 149.8 ms | 7 |
| App Library | 676 | 22.3 s | 48.8 | 33.3 ms | 58.3 ms | 83.3 ms | 474 |
| App Library | 677 | 20.2 s | 54.7 | 33.3 ms | 49.9 ms | 91.5 ms | 344 |

All captures had complete latency-history coverage. The Home Screen and candidate Settings maxima occurred at the first recorded interval. Home Screen GPU temperatures rose from 59.2 to 87.9 °C on 676 and 62.8 to 88.0 °C on 677, ending at GPU severity 3. App Library started at 52.6 and 53.4 °C and ended at 76.8 and 76.1 °C respectively, with GPU severity 0 throughout those endpoints. These single captures show the measured distributions; repeated alternating runs are still needed to attribute a sustained FPS gain. App Library and transition tails remain short of the 120 FPS target.

Screenshots confirmed the App Library category grid before and after scrolling and after Android Home/reentry. The Android app (PID 21694), GPU host (23530) and backboardd (23865) retained their PID/start-time identities across that reentry. The final Android crash buffer was empty, and the restarted GPU host emitted zero `m2v-passes` lines. Local APKs, presentation/thermal samples and process checks are under `work/vivo/pace-deadline/`.

The preceding pass trace was fully parsed: 227 sampled command buffers, 1,621 intervals (1,158 render and 463 compute), 522.089 ms of summed interval time, with no unknown durations, truncation, malformed intervals or recorded encoder interruptions. The two longest command buffers took 10.666 and 10.468 ms; their full-screen `Load` render intervals summed to 5.225 and 4.416 ms, plus 2.305 and 2.445 ms for the 150×320 downsample respectively. These samples identify expensive GPU work; a sampled command buffer is not a display frame, and its intervals include GPU stalls.

## 2026-12-16 upstream merge through c5efe1f

Updated the GPU pins to metal2vulkan `13d88d6` and reims-vgpu `35ae0d8`. Ported the Mali render-pass and sampler changes, copied-memory range tracking, and synchronization counters to the new patch series. The new reims-vgpu uses the compiled shaders’ unbound memory accesses to decide whether to synchronize escaped copies, including skipping them for blit-only work.

The first merged APK failed to boot because `kevent::collect` counted each delivered event twice. The boot trace showed an empty event after the real event, then launchd exited on SIGSEGV. A single delivery now updates the event count and diagnostics before knote reclamation. The macOS host integration tests check one delivery each for user and Mach-port events and pass with the updated test shims.

On the Vivo V2419A, APK `0.8-167-g41fd5ee-dirty` (678), SHA-256 `7e99173d8c599b6662dbcd16a19c765d6630f18f53af3d92570581445404ae22`, booted to the iOS Home Screen and opened Settings and App Library. The device APK matched the local hash. Triangle and compute readback, `replaceRegion` concurrency, and three framebuffer-fetch readbacks passed. Android’s crash buffer gained no entries during the checks. The Android app and GPU host kept their process IDs across Android Home and reentry.

SurfaceFlinger traces from guest-panel gestures measured 70.8 FPS with a 33.3 ms P95 on the Home Screen, 83.3 FPS with a 25.0 ms P95 in Settings, and 52.2 FPS with a 33.3 ms P95 in App Library. These runs included pauses between gestures and used the panel link for input. Prior Android-input results used a different capture method. The initial Android-input runs did not show the expected interaction and were discarded. Screenshots, presentation traces, crash-log comparisons and readback logs are in `work/vivo/merge-c5efe1f/`.

Both GPU patch series replayed and exported cleanly. The runtime’s host suite passed 316 tests, with two ignored. Its source-policy check flagged the patched Qualcomm and ARM driver checks and the SPIR-V dump environment variable.

## Device and firmware

- Device V2419A, Vivo X200 Pro mini, Android 15, MT6991, Mali-G925-Immortalis MC12, vendor Vulkan r49p1.
- Guest firmware iOS 27.2.1, build 24B156, device identifier iPhone14,7.
- The prepared firmware archive was exported with root to `/data/local/tmp/idroid-firmware-backup/24B156-prepared.tar` on the Vivo. The last verified size was 22,601,470,464 bytes and the mode was 0600.
- The archive passed its SHA-256 check and extracted into a fresh app-owned directory on the Vivo. It ran the signed `hello` guest to exit 0. It also booted SpringBoard with Vulkan compositing after restoring the 8-bit framebuffer preference. Screenshots confirmed loaded icons, a swipe to the second Home Screen page, and the Settings screen. The active installation stayed in use throughout.
- Firmware binaries, shared caches, device trees, and extracted Apple material must stay off GitHub. Restore the archive to a replacement device only after checking its hash and available storage.

The tested archive contains `root/`, `firmware/`, and `disks/`. For a
smoke check on this rooted Vivo, copy it into a new directory under
`files/dev/` using `run-as dev.idroid.panel.vivolab` for the extraction.
The root ADB shell reads the archive, and the app account owns the extracted
files. From that same app account, run the development ikernel with
`--root STAGE/root --scratch STAGE/run --panel-port 0 /usr/local/bin/restore-hello`.
Put the built and signed `build/guest/hello` at
`STAGE/root/usr/local/bin/restore-hello` first. Use an absolute path for
`STAGE` and create its `run` directory before launching ikernel.

For a graphical check, the tested archive needs the iDroid-managed preference
`CAEnableDeepFramebuffer = false` in
`root/private/var/Managed Preferences/mobile/.GlobalPreferences.plist`.
The archived directory lacks that file. Without it, backboardd selected a
1170×2532 two-plane framebuffer that the panel link rejected. A normal APK
boot installs the preference through `GuestFiles.install`. The independent
test copied it from the installed volume to the staged volume as the app
user before booting. The Vivo also has a companion archive at
`/data/local/tmp/idroid-firmware-backup/24B156-vivo-boot-preference.tar`
with a `.sha256` file. Both archives can be extracted into the same
staging directory. The companion archive was verified against the tested
preference and contains that one file. See [GuestFiles.java](../app/src/dev/idroid/panel/GuestFiles.java).

The graphical test ran the installed `libgpuhost.so` with its own working
directory and abstract socket, then ran the installed `libikernel.so` with
`--root STAGE/root --scratch STAGE/run --panel-port 27252`, the APK's Core
Animation options, and `/sbin/launchd`. It used `adb forward tcp:27252 tcp:27252`
and `IDROID_PANEL_PORT=27252 tools/panel.py` for touch and screenshots. The
GPU host log confirmed backboardd executing Vulkan command buffers. The
Android crash buffer was empty for that run. The guest log later recorded
one `logd` breakpoint. The archive's launchd cache differs from the current
installation's cache.
This check covers basic GUI startup and interaction on the Vivo with the 282
APK binaries. See [the app's GPU options](../app/src/dev/idroid/panel/Gpu.java).

## 2026-12-13 device verification

The rooted device was verified as Vivo V2419A with Android root shell `uid=0` and Mali-G925-Immortalis MC12. The installed iOS GUI booted with the vendor Vulkan driver and displayed the Home Screen without visual corruption. Three short Home Screen measurements using `IDROID_TARGET=app` and APK package `dev.idroid.panel.vivolab` presented 99.4 FPS over 3.2 seconds, 104.4 FPS over 5.4 seconds, and 94.8 FPS over 2.2 seconds. The 5.4-second run had a 16.6 ms P95 and no interval at or above 100 ms. These are short warm-up measurements and do not establish sustained 120 FPS or a 100x gain.

The following GPU checks passed on the Vivo with the existing build. `scripts/test-gpu.sh --script gpu/tests/stress.sh` completed nine contexts, including the killed-context case. `metalblurcheck` with the 572x862 to 580x870 replay completed with zero mismatches across eight mip levels. The measured candidate dispatches were about 0.87--1.01 ms in the synthetic zero-uniform replay, so this run is a correctness check and is not comparable to the historical trace-specific uniform benchmark.

The device reported thermal status 0 during these checks. Its Mali devfreq exposed a 338 MHz minimum and 1.508 GHz maximum, while the idle reading returned 26 MHz. No persistent root frequency override was applied because earlier Vivo measurements showed overlapping end-to-end frame rates and increased thermal risk at a raised floor.

The repository now includes `gpu/perf/vivo-baseline.sh` for repeatable panel-layer frame timing, device thermal and frequency sampling, Android crash-log capture, and runtime logs. It uses `IDROID_TARGET=app`, records results under the ignored `work/vivo/baseline/`, and avoids Vivo `screencap`. `gpu/perf/vivo-interaction.sh` runs the ten-minute sequence over the panel link, including Home Screen swipes, Settings scrolling, Photos, Safari, multitasking, and Control Center. `gpu/perf/vivo-gpu-tune.sh` adds an explicit, root-only temporary Mali minimum-frequency experiment with saved-state restoration, a ten-minute cap, and thermal cutoffs. It has not changed the device's 338 MHz minimum.

On the installed test APK, triangle, IOSurface texture readback, surface-close, nine-context stress, and the 1170×2532 three-attachment framebuffer-fetch readback all passed. The framebuffer-fetch test reported zero wrong pixels in both rounds. The kernel/GPU regression suite passed all nine guest tests with and without the host. A short two-swipe presentation sample measured 104.7 FPS with a 16.6 ms P95 and complete latency-history coverage. A separate two-swipe sample measured 96.3 FPS with a 16.6 ms P95 and complete coverage. These brief measurements do not replace the planned ten-minute interactive run.

The automated ten-minute panel interaction completed on the Vivo with the app still in the foreground and an empty Android crash buffer. The thermal service status stayed at 0, while its GPU sensor reported severity 3 in 13 of 286 samples and peaked at 94.7 °C. The Mali frequency floor remained 338 MHz. SurfaceFlinger TimeStats attributed 9,761 panel frames and zero dropped frames during the run. The latency sampler retained 9,549 frame intervals across its ring-buffer observations, with 76 unobserved stretches, so those intervals do not form a complete ten-minute presentation trace. Captured intervals had a 57.9 FPS mean, 91.4 ms P95, 108.0 ms P99, and a 539.7 ms maximum. Runtime logs include pipeline refusal reports for the Android camera service. Triangle, IOSurface, framebuffer-fetch, surface-close, and context stress readbacks passed independently. This run therefore verifies ten-minute process survival and the listed GPU regressions, while the presentation-tail and full-trace acceptance criteria remain unmet.

The only new fatal message observed while collecting screenshots was from Android's `/system/bin/screencap`, with a tombstone backtrace through `mapper.mediatek.so` `RegisteredHandlePool::remove` and `GraphicBuffer::~GraphicBuffer`. The crashing process was `screencap`, not `libgpuhost.so`, `libgpuhost` or `libikernel.so`. The iDroid processes remained alive and the GUI continued to render. This is a vendor screenshot utility failure and is excluded from the iDroid GPU regression result.

## Delivered code

The important milestones on `main` are listed below.

| Commit | Result |
| --- | --- |
| `2a74d27` | Recorded the Mali shared-buffer import limits. The tested driver did not provide a safe permanent zero-copy path for the guest's mappings. |
| `68a47d1` | Removed redundant in-pass framebuffer-fetch barriers for the two-subpass Vulkan path while preserving the required single-subpass barrier. |
| `031dea8` | Fixed IOSurface block cleanup ordering after a guest GPU context exits. |
| `c30ae79` | Added the opt-in `--log frame-stages` trace for input enqueue, guest swap stages, and host-clock correlation. |
| `2da0714` | Merged upstream `main`. |
| `e156431` | Restored reproducible GPU patch application and preserved the shader cache version. |
| `a89c125` | Preserved local launchd jobs during policy migration and restored `fwprep job -policy-only`. |
| `ff9a886` | Measured writable-buffer synchronization separately at submission and completion. |
| `fb8feca` | Limited copied-buffer synchronization to the bound buffer's span in a shared slab. |
| `8bebbad` | Measured which resources force whole-copy comparisons at GPU submission. |
| `28fd5ad` | Limited synchronization for buffer-backed 2D textures to their rows. |
| `88b25f9` | Coalesced adjacent 4 KiB chunks before applying the range limit. |
| `665ed37` | Replaced the fragmented-range fallback with a bounded bitmap. |
| `a3f7017` | Correlated missed Android presentation slots with buffer readiness on Vivo. |
| `7adccfe` | Compared Android frame timeline scheduling settings over ten Vivo runs. |
| `556ebce` | Matched missed refresh slots to direct acquire, latch, and present timing. |
| `6d12591` | Merged upstream v0.5 at `45d4d35`. |
| `32d53ea` | Regenerated the merged GPU patch series and kept the Vivo optimizations. |
| `00a94b2` | Added the `metalblurcheck` guest test for pixel comparisons across output mip levels. |
| `60114f4` | Linked timed Vulkan submissions to their guest queues and captured the 19×28 Home Screen workload. |
| `0980ac5` | Added interleaved GPU batch timing to the blur pixel regression. |
| `9598e4d` | Added cooperative imageblock initialization while keeping shader push-field loads in the entry block. |
| `2252af6` | Merged upstream through `40abc64` with the upstream guarded descriptors and copy write tracking, Vivo fence and bitmap handling, and cooperative imageblock initialization. |
| `70db701` | Merged upstream PR #651 for DNS-SD lookups over its local socket. |
| `4cfe146` | Moved the firmware DNS-SD listener to the bridge's launchd job and tested ownership transfer in fwprep. |
| `e7fa63c` | Merged upstream through `c53c65e`, including semaphore interruption, jetsam, refused-pipeline caching, XR10 mask blending, boot diagnostics and experimental iPad support. Re-exported the GPU patches after resolving XR10 patch order and cache version conflicts. |

The real-device GPU tests covered triangle, compute, IOSurface readback, framebuffer fetch, surface cleanup, and concurrent context stress. The local fwprep tests passed. The Metal2Vulkan runtime suite reported 268 passing tests, 2 ignored, and one `one_path::the_product_sources_take_one_path_for_every_device` failure. That check flags a Qualcomm driver-ID branch and environment reads in the SPIR-V dump diagnostics.

## Last measured state

On signed APK 288, Home Screen swipes presented 114.2 FPS over 19.2 seconds with an 8.5 ms P95. App Library scrolling presented 60.6 FPS over 17.7 seconds with a 25.0 ms P95 and a 91.5 ms longest interval. The preceding 287 capture presented 61.3 FPS with the same P95. Their temperatures differ, and these single captures do not establish a performance improvement. The compositor, SpringBoard and GPU host retained their PIDs across Android Home and reentry. The Android crash buffer contained no entries during the 288 checks. See the [upstream c53c65e validation](gpu/mali-g925.md#after-merging-upstream-through-c53c65e).

Weather still shows `--` in APK 288. A fresh trace with `--only Weather,weatherd` and `OS_ACTIVITY_DT_MODE=1` records `AMSFairPlayGetHardwareInfo` error `-42184`, followed by `AMSErrorDomain` code 12, `Mescal Failed Failed to fetch hardware info`, and failure to create the local request signature. Available-dataset requests for saved Beijing, Shanghai and Chongqing locations then fail with that same error. The guest DNS probe still resolves Baidu and Bing with `AF_INET` and `AF_UNSPEC`. Android location forwarding is also absent from this build. Upstream's Weather issue remains open and its location bridge PR remains unmerged as of this check. Local evidence is under `work/vivo/weather/trace-288.log` and `work/vivo/upstream-c53c65e/network-final.log`. [Weather issue #576](https://github.com/tiann/iDroid/issues/576), [location PR #459](https://github.com/tiann/iDroid/pull/459)

A follow-up isolated the missing service backend. The ordinary launchd policy removes `com.apple.fairplayd.H2` because its hardware backend is absent. A temporary boot added an unchanged firmware daemon with its original Mach services to the prepared launchd cache. Across four launch attempts, the daemon matched `com_apple_driver_FairPlayIOKit`, received no matching service, and exited. No `fairplayd.H2` process remained. Restoring only the launchd job therefore does not supply Weather's signing dependency. The missing driver is the next observed blocker. Driver support and successful signing remain unimplemented and unverified.

The test launchd cache and logging arguments were restored byte-for-byte to their saved values. The Vivo remains on APK 288 with launch policy v12 and ordinary frame logging. Local evidence is under `work/vivo/weather/service-check/`, including `boot.log` and the saved configuration used for the restoration check. Keep its firmware plists, raw guest traces and screenshots out of git. Further Weather work needs to establish whether the firmware has a supported signing path on the available hardware and then verify actual city dataset responses. DNS resolution or Android location forwarding alone does not verify that stage.

On the installed version 284 APK, the Vivo presented Home Screen swipes at 112.9 FPS with an 8.5 ms P95. App Library swipes reached 61.6 FPS with a 25.0 ms P95. Their longest interval was 183.1 ms at the start, and 86.0 ms after discarding 0.5 seconds at each end. The working processes survived Android Home and reentry, the crash log was empty, and the graphics readback and cleanup tests passed. Android refused the GPU host's performance hint session. See the [upstream 40abc64 validation](gpu/mali-g925.md#after-merging-upstream-through-40abc64).

On APK 284, Safari could open `https://www.baidu.com` over Android Wi-Fi, while IPv4 TCP `getaddrinfo()` returned `EAI_NONAME` for `www.baidu.com` and `cn.bing.com`. APK 285 reproduced both lookup failures with the PR #651 DNS binary from upstream CI. The firmware's launchd job already owned `/var/run/mDNSResponder`, and a direct `net.idroid.resolve4` probe returned addresses for both names. [iDroid issue #210](https://github.com/tiann/iDroid/issues/210), [PR #651 APK build](https://github.com/tiann/iDroid/actions/runs/48845204015)

On APK 287, launchd handed its listener to `dev.idroid.dns`. A signed guest probe returned one IPv4 address for `www.baidu.com` and two for `cn.bing.com` with both `AF_INET` and `AF_UNSPEC`. The probe also resolved numeric `1.1.1.1` and returned `EAI_NONAME` for `nonexistent.invalid`. Safari opened and reloaded the Baidu page. The Android crash log recorded no entries during this check. The bridge currently returns IPv4 records. The tested daemon was cross-linked as arm64 on Linux using Darwin ABI declarations. It still needs a build of this follow-up commit with the standard Xcode arm64e toolchain.

On version 283, three App Library runs presented 61.4–63.6 FPS for 17.5 seconds each. Their P95 was 25.0 ms and their longest intervals ranged from 58.2 to 69.3 ms. The Android display reported 120 Hz throughout the third run. The compositor was already submitting about 60–66 frames per second, and the first two runs reported zero GPU host display drops or release waits in every full sample. A separate Vulkan trace measured a 13.1 ms median across submissions with full-screen passes. See the [App Library capture](gpu/mali-g925.md#app-library-vertical-scrolling).

In a short diagnostic comparison at GPU thermal severity 0, App Library GPU submissions had a 10.3 ms median in both runs. The common 16-pass workload spent 2.18–2.38 ms in the background downsample and 2.26–2.29 ms in its longest full-screen pass. Additional timestamps placed 2.11–2.24 ms inside the downsample's Vulkan rendering interval, with a 0.07 ms median difference from the complete pass. The signed 283 APK was restored and verified. See the [individual pass captures](gpu/mali-g925.md#app-library-render-pass-timings).

Querying the image size directly reduced the downsample median by 0.06–0.30 ms in four matched comparisons. Presented FPS overlapped and P95 stayed near 25 ms. Five offline shader comparisons verified that the direct form lets the optimizer combine 12–28 level-0 size queries into two without reducing the number of sampling instructions. The comparison APK used the direct form and kept the original query count. See the [direct image size query comparison](gpu/mali-g925.md#direct-image-size-queries-during-sampling).

A follow-up did combine repeated size queries in the translator. The five sampled shader variants each used two size queries. The two candidate runs presented 61.3–63.8 FPS and both controls presented 62.2 FPS. P95 stayed at 25.0 ms. The candidate was set aside. See the [shader reuse comparison](gpu/mali-g925.md#reusing-texture-dimensions-within-a-shader).

Version 283 presented 115.1 FPS over 23.5 seconds on the Home Screen and 114.2 FPS over 17.0 seconds in Settings. Five Android background and foreground cycles resumed presenting and retained the asynchronous release-fence path on Android 15. The smoke test produced an empty Android crash log and retained the guest and GPU host processes.

The Android camera bridge now copies 0° and 180° NV12 frames using ARM64 NEON. An ARM64 probe compared 1,058 outputs against a scalar reference, including rows that ended at a guard page. Two runs per build on the Vivo measured these median copy times.

| Camera workload | Java | NEON |
| --- | ---: | ---: |
| Rear preview, 1440×1080 | 3.12 ms | 0.79 ms |
| Front preview, 1440×1080 | 6.01 ms | 0.91 ms |
| Rear still buffer, 4096×3072 | 20.50 ms | 5.79 ms |
| Front still buffer, 3264×2448 | 24.99 ms | 3.77 ms |

Each build supplied 360 measured preview copies and eight still copies per lens. The camera socket delivered about 29 preview FPS in both builds. These measurements cover the Android copy stage, and shutter-time delivery gaps still occurred.

With the uninstrumented signed build, the iOS Camera captured a rear 4096×3072 JPEG and a front 2500×1874 JPEG. Both decoded fully and contained varying luminance. After switching lenses and exiting Camera, Home Screen swipes presented 114.9 FPS over 40.1 seconds, with an 8.4 ms P95 interval and a 99.9 ms maximum at the start of the capture. The Android crash log was empty and the GPU host, SpringBoard, and camera daemon kept their PIDs.

The IOSurface fix accepts the explicit allocation sizes used by `cameracaptured`. The 514×514 RGBA and 360×1 A008 surfaces end at the last pixel of their final row. The previous kernel rejected both. A signed guest probe on the Vivo created both surfaces with the fixed kernel and wrote and read the last byte. The associated allocation refusals disappeared from the boot log. The installed build presented 114.8 FPS over 58.6 seconds of Home Screen swipes, with an 8.5 ms P95 interval and a 99.9 ms interval at the start of the capture. The Android crash log was empty, and the GPU host, SpringBoard, and camera daemon kept their PIDs. The fixed kernel also passed the existing tiled surface test and the triangle, compute, IOSurface, and three-attachment 1170×2532 framebuffer-fetch readbacks. The GPU log still refused several camera pipelines, including the `R10Unorm_PACKED` render target.

The updated `surfacetiles` guest test failed on the compact allocation with the previous kernel and passed with the fixed kernel. The iOS Camera opened, and Android logged a 1440×1080 rear Camera2 preview stream. The check stopped before taking a photo. A screenshot-verified Settings comparison with `gpu/perf/drag.sh settings 32` measured 112.9 FPS on the baseline and 112.4 FPS on the fixed build. Both P95 intervals were 8.5 ms and both crash logs were empty. The first recorded interval measured 74.9 ms on the baseline and 158.2 ms on the fixed build. Those maxima cover the start of the capture.

The Vulkan render-pass cache experiment measured 114.4–114.6 FPS across four interleaved Home Screen runs and was left out of the release. The associated GPU test repair restored compilation and passed the viewport, layered rendering, attachment readback, and render-pass tests under Vulkan validation. See the [render-pass cache comparison](gpu/mali-g925.md#reusing-render-pass-objects-for-interrupted-encoders).

Version 282 presented 115.6 FPS over 117.2 seconds of Home Screen swipes, with an 8.5 ms P95 and a 99.8 ms longest interval. The fresh 281 comparison presented 113.8 FPS over 117.4 seconds. Version 282 kept the same SpringBoard and GPU host PIDs, produced an empty Android crash log, and passed the on-device triangle, compute, IOSurface and framebuffer-fetch readbacks. See the [presentation comparison and regression checks](gpu/mali-g925.md#presentation-on-the-vivo-test-apk).

Reversing the APK order gave 115.6 FPS on 282 and 113.4 FPS on 281. Intervals of at least 24 ms fell from 147 to 10. Both 282 desktop captures had their longest intervals at the start of the latency history. Settings on 282 ranged from 111.0 to 115.2 FPS across two runs.

An instrumented 282 Settings run matched a 124.9 ms presentation gap to a guest swap queued 89.2 ms after the first missed refresh slot. In the same capture, 69 of 71 single-slot gaps had a matched app transaction submitted before that slot. After restoring 282 and removing GPU command tracing, Home Screen swipes presented at 115.2 FPS for 117.0 seconds and Settings at 112.6 FPS for 17.1 seconds. See the [version 282 frame timing](gpu/mali-g925.md#presentation-on-the-vivo-test-apk).

The 282 scheduler traces measured 114.8–116.1 FPS in three sustained Settings runs. The longest presentation interval was 41.6 ms. Touches continued through it and Preferences ran for 23.2 ms of the 43 ms between guest submissions. Ten screen-verified short Settings traces peaked at 58.3 ms. The benchmark now locates its longest interval in the capture, which puts the earlier 149.8 ms interval at the start and the separate 124.9 ms interval 9.511 seconds in. See the [Settings touch and scheduler traces](gpu/mali-g925.md#settings-touch-and-scheduler-traces).

Seven screen-verified 282 captures measured first-swipe gaps on both Home Screen pages. The first page reached a 66.6 ms presentation interval with 48.0 ms of SpringBoard main-thread work between guest submissions. On the second page the longest submission gaps spanned 33–40 ms and the following GPU shared-event waits took 12–17 ms. In a separate paced-input trial, unbuffered Android dispatch cut median event-to-guest delay from 7–8 ms to 1 ms. Both unbuffered 240 Hz input runs had 74.9 ms intervals, and the release retains default delivery. See the [first-swipe traces](gpu/mali-g925.md#first-home-screen-swipe-on-version-282) and [touch comparison](gpu/mali-g925.md#android-touch-batching-on-vivo).

Two sets of ten first-swipe captures linked presented buffers to the guest. Both sets found late guest submissions and swaps that entered the queue before the refresh but missed it while waiting for a GPU event. In the second set, all seven waits of at least 12 ms on the second page matched a Vulkan submission containing the 18×28 blur copy. The three commands whose pending events crossed the first missed refresh had GPU timestamp spans of 7.6–8.8 ms. A separate on-device replay measured the isolated copy at 4.925 ms with the 281 library and 0.377 ms with 282. All eight mip hashes matched. See the [first-swipe swap matches and replay](gpu/mali-g925.md#matching-first-swipe-gaps-to-guest-swaps-on-version-282).

Individual pass timings on 282 identified the final 1170×2532 render pass as the longest in eight matched second-page GPU submissions at 4.57–6.27 ms. The four timed blur copies took 1.18–1.25 ms. Raising the Mali stack floor to 650 MHz still produced two 41.6 ms presentation intervals in four swipes with the original signed APK. The regular 338 MHz floor was restored. See the [render pass timing](gpu/mali-g925.md#full-screen-compositor-pass-during-the-second-page-swipe) and [GPU clock comparison](gpu/mali-g925.md#temporary-gpu-frequency-floor-during-second-page-swipes).

The diagnostic two-subpass Mali path passed the same basic framebuffer-fetch test as the one-subpass path. Four alternating sustained comparisons measured 112.4–114.4 FPS across both paths. The two-subpass path gave shorter intervals on the second idle-start swipe of each measured boot. Those windows included the end of the idle period. See the [two-subpass experiment and pixel checks](gpu/mali-g925.md#comparing-one-and-two-vulkan-subpasses-on-mali).

Twenty follow-up swipes verified the loaded Home Screen icons and used only complete intervals within guest touch down and up. The one-subpass and two-subpass runs averaged 109.0 and 108.9 FPS. Each swipe had one interval of at least 24 ms. In the early waits of at least 12 ms, the final full-screen pass took a median of 6.00 and 5.97 ms respectively. The installed build retains the one-subpass path on Mali. See the [matched swipe comparison](gpu/mali-g925.md#two-subpass-comparison-after-the-icons-load).

One five-swipe run with Memoryless scratch attachment stores disabled measured a 5.77 ms median for the final pass during early GPU waits, compared with 6.08 ms in the baseline. Both runs still had a gap of at least 24 ms per swipe. The framebuffer-fetch readback passed, and one attempt with discard enabled stayed at the Apple logo. The installed build uses the original store operations. See the [scratch attachment experiment](gpu/mali-g925.md#discarding-pass-local-colour-attachments-on-mali).

An interleaved standalone Vulkan benchmark measured a 0.473 ms median for ordinary and lazily allocated attachments with `DONT_CARE`, compared with 0.845 ms for ordinary attachments with `STORE`. Every mode produced identical output in all four runs. The test used two Vulkan subpasses and covers GPU execution only. See the [allocation and interruption comparison](gpu/mali-g925.md#transient-lazy-allocation-with-interleaved-vulkan-timing).

After the upstream v0.5 integration, an earlier version 281 run presented 113.4 FPS over 117.4 seconds of Home Screen swipes with an 8.7 ms P95 interval and an 83.2 ms longest interval. Five Android Home and reentry cycles preserved the iOS and GPU host processes. See the [v0.5 integration and Vivo comparison](gpu/mali-g925.md#upstream-v05-integration-on-2026-12-12).

The updated Vivo test package, version 252 from `a89c125`, presented Home Screen swipes for 117.1 seconds at 112.8 FPS. The 95th-percentile interval was 16.5 ms and the longest interval was 99.9 ms. The Android crash log was empty for that run. The previous installed APK reached 112.6 FPS in the same workload. The new build reached 87.5 °C and reported GPU thermal throttling. The full comparison and build details are in [Mali-G925 on the Vivo X200 Pro mini](gpu/mali-g925.md#after-the-upstream-merge-on-2026-12-11).

Three idle-start captures showed that the first slow frame included a 34–54 ms gap between guest submissions and a further 19–20 ms GPU shared-event wait. The host present call returned within 1 ms. Eight temporary CPU utilization-floor comparisons did not remove the early 66 ms presentation gaps. The scheduling experiment restored the default settings after every run.

The new build also recorded a 74.9 ms presentation interval during the first swipe after idle, with a 71 ms gap between guest swap submissions. In a follow-up scheduling capture, SpringBoard's main thread ran for 46.8 ms of a 51 ms submission gap. Simpleperf samples in three further long intervals frequently included SpringBoardHome. See the [scheduler findings](gpu/mali-g925.md#springboard-scheduling-during-the-first-swipe).

The GPU sync counters now distinguish commit-side copy-in from completion-side write-back. Copy-in took 81–82% of measured writable sync time in two Vivo swipe runs. See the [copy measurements](gpu/mali-g925.md#cpu-copy-in-and-gpu-write-back).

Synchronizing the bound buffer's span within a shared slab reduced the volume of GPU-to-CPU comparisons by 76% in a four-run Vivo comparison. CPU-to-GPU scanning remains the larger workload. See the [buffer span measurements](gpu/mali-g925.md#synchronizing-buffer-spans-in-shared-slabs).

Texture use triggered about 98% of the measured CPU-to-GPU comparisons in two Vivo runs. The counts attributed no whole-copy scans to heap use, escaped addresses, or the range limit. See the [texture scan measurements](gpu/mali-g925.md#whole-copy-scans-triggered-by-textures).

The texture-span build limits synchronization for single-level buffer-backed 2D textures to their rows. Two short Vivo runs averaged 36% fewer CPU-to-GPU comparison bytes and 29% less copy-in time. Over 117.3 seconds, it presented 113.2 FPS with an 11.0 ms P95 interval and an empty Android crash log. See the [texture range measurements](gpu/mali-g925.md#synchronizing-the-rows-of-buffer-backed-textures).

Coalescing adjacent 4 KiB chunks reduced the volume of scans attributed to the range-count limit by 24% on average in four long Vivo runs. Total comparison volume fell 1.4%. See the [chunk coalescing measurements](gpu/mali-g925.md#coalescing-synchronization-ranges-at-4-kib).

The bitmap build tracks fragmented ranges with a bounded bitmap. The range-limit count fell to zero in two 117.3-second runs. CPU-to-GPU comparison volume fell 10.0% and copy-in time fell 6.0% against the coalesced baseline. The two bitmap runs presented 113.6 and 113.2 FPS and had empty Android crash logs. See the [bitmap measurements](gpu/mali-g925.md#bitmap-for-fragmented-synchronization-ranges).

In three sustained swipe traces, 166 of 201 intervals that skipped one refresh slot had a subsequent displayed buffer ready at least 2 ms before the slot. For intervals that skipped two or more slots, 40 of 43 subsequent buffers became ready after the first missed slot. A ten-run comparison tested longer eligibility windows, a shorter latch margin, and setting only the vsync ID. The longer windows raised buffer-ready-to-present P95 without a repeatable increase in presented FPS. After restoring the bitmap APK with the 30 ms window and 1.8 ms margin, a 117.4-second run measured 113.1 FPS, an 11.1 ms P95 interval, and a longest interval of 91.5 ms. The Android crash buffer was empty. See the [timing traces](gpu/mali-g925.md#missed-presentation-slots-during-sustained-swipes) and [scheduling comparison](gpu/mali-g925.md#frame-timeline-window-and-latch-margin).

Three further traces recorded actual acquire and present fences from the app. The next frame had already reached the app for all 193 single-slot gaps. It reached the app after the first missed slot for 18 of 34 longer gaps. Where the acquire fence was signaled in the callback, its timestamp matched SurfaceFlinger for all 196 measured gaps. See the [direct fence measurements](gpu/mali-g925.md#direct-acquire-and-latch-measurements-on-vivo).

Version 281 traces linked guest swaps to Vulkan image delivery and Android presentation. In 13 longer gaps the next frame reached the app after the first missed slot. The guest was still waiting for its shared event in seven. The diagnostic runs presented 113.1 FPS on the Home Screen and 111.7 FPS in Settings. Three first-swipe captures per screen found SpringBoard running for 25.3 ms of one 25.5 ms gap between Home Screen swap submissions. See the [GPU pipeline and first-swipe measurements](gpu/mali-g925.md#guest-swap-through-android-presentation-on-vivo).

The next traces linked 5,308 display-event waits to Vulkan command completions, including all 83 waits of at least 12 ms. The median time from the start of a slow wait to the GPU end was 13.05–18.57 ms across the three runs. The measured completion-ring wake path took a fraction of a millisecond at the median. Draw tracing narrowed the candidates to backboardd command streams that combined full-screen render passes and blur input copies. See the [shared-event measurements](gpu/mali-g925.md#where-the-vivo-shared-event-wait-is-spent).

Per-pass timing associated every wait of at least 12 ms with its Vulkan producer in three more captures. On the first Home Screen run, the 19×28 blur copy took a median 11.91 ms in long waits. On the second run, 11 of the 18 long waits spent more time before the first GPU timestamp than executing the producer. A temporary 650 MHz GPU stack floor reduced the measured copy outliers. Presented FPS overlapped, and the regular 338 MHz floor was restored. See the [per-pass and frequency measurements](gpu/mali-g925.md#vulkan-pass-timings-during-blur).

On the restored APK, the existing `metalblur` timing test measured a 12.7 ms median for 32×32 workgroups in both runs, and 9.2 ms and 3.9 ms for 16×16. These runs used same-format textures and did not validate the pixels. The separate triangle and compute readback test passed. See the [workgroup measurements](gpu/mali-g925.md#vulkan-pass-timings-during-blur).

The `metalblurcheck` guest test reproduces a traced boot dispatch with distinct input and output formats and compares every output mip. The 20×20 group with a 32×32 imageblock matched itself on the Vivo. Every smaller group or imageblock tested changed pixels. Preserve the guest dispatch dimensions while optimizing how the runtime translates and schedules it. See the [pixel comparison](gpu/mali-g925.md#pixel-comparison-at-the-compositors-dispatch-dimensions).

An isolated comparison of the original and optimized SPIR-V matched all pixels in the small boot dispatch. Later batch medians were 1.434 ms and 1.432 ms per dispatch at the regular GPU floor. Vivo is running the original version 281 APK again, with a verified APK hash. A 25.8-second Home Screen swipe test presented 112.0 FPS with a 16.5 ms P95, a 108.1 ms maximum, and an empty Android crash log. See the [SPIR-V comparison](gpu/mali-g925.md#spir-v-optimization-with-the-original-dispatch-dimensions).

Across seven existing regular-floor traces, the 40 slow display waits dominated by time before GPU execution overlapped other traced command buffer intervals by 98.8% at the median. Other work from the same compositor context accounted for most of the interval in 38 cases. In 29 Home Screen waits, the dominant overlapping buffers spent the most time in a 19×28 compute dispatch. Settings showed two different grid sizes. See the [command buffer overlap](gpu/mali-g925.md#overlap-with-other-command-buffers-before-gpu-execution).

Four new traces tied all 6,540 submissions with guest IDs to their queues. All 94 Home Screen submissions delayed by at least 8 ms overlapped most with a buffer containing the 19×28 blur dispatch. The largest overlap was with another buffer on the same queue in 64 cases and an earlier part of the same guest buffer in 30. The new trace passed both targeted Android tests. The 19×28 replay also showed 172,368 incorrect pixels with the 16×16 workgroup. See the [queue trace](gpu/mali-g925.md#overlap-with-other-command-buffers-before-gpu-execution) and [pixel comparison](gpu/mali-g925.md#pixel-comparison-at-the-compositors-dispatch-dimensions).

Removing two duplicate barriers from the Vulkan translation of the 19×28 dispatch preserved every pixel. Four runs per variant measured 5.160 ms per later dispatch for the original and 5.222 ms with the two barriers removed. Requesting unrolling of the two slice-write loops also preserved every pixel and produced overlapping times. Both variants ran in an isolated GPU host. The installed version 281 APK booted using the existing prepared firmware and its SHA-256 matched the baseline. A 23.5-second swipe test on the restored APK presented 113.0 FPS with an 8.5 ms P95 interval, a 99.8 ms maximum and an empty Android crash log. See the [shader comparisons](gpu/mali-g925.md#removing-duplicate-barriers-in-the-1928-dispatch).

The 19×28 replay measured 5.20 ms per dispatch with the driver-provided workgroup initializer and 0.50 ms after removing it. A cooperative clear of the full array followed by a barrier preserved all eight mips and measured 0.64 ms. Two follow-up runs requesting unrolling measured 0.34 ms. These were isolated shader replacements using the installed Metal bundle and prepared firmware. See the [workgroup initialization measurements](gpu/mali-g925.md#threadgroup-memory-initialization-in-the-1928-dispatch).

The first translator integration failed the Vivo blur pipeline with `Internal(Verify)` and was reverted by `e4b4531`. Keeping the push-field loads in the function entry block fixed the refusal. With the corrected translator, three interleaved runs per build lowered the replay's median GPU time from 5.182 to 0.310 ms per dispatch. All eight mip hashes agreed. A fresh version 281 baseline run presented 113.8 FPS during 117.4 seconds of Home Screen swipes, with an 8.5 ms P95, a 99.7 ms longest interval, and an empty Android crash log. See the [translator comparison](gpu/mali-g925.md#threadgroup-memory-initialization-in-the-1928-dispatch).

The 24B156 launch cache gives `chronod` a false `RunAtLoad` value. Two boots with a test migration forcing it to true, and another with the local App Intents registry `linkd` also restored, each still logged 12 `CHSIntentReference` failures across four control widgets. The Vivo was restored to the 282 APK and its previous launchd policy after the comparison.

## Next experiments

1. Measure the App Library full-screen composition pass and determine how much of its time comes from the glass draw and attachment handling. Compare the current build against the version 283 scroll capture.
2. Match late Settings guest submissions to the foreground guest's first transaction and the compositor wakeup. Confirm the displayed screen at the start of longer captures.
3. Check how the renderer can identify Memoryless attachments whose pixels are never needed after a Vulkan pass ends. Test store elision using those lifetimes on the Vivo compositor. The standalone benchmark showed similar timings with ordinary and lazy allocations when stores were discarded.
4. Characterize the camera's `R10Unorm_PACKED` attachment writes with a pixel readback before adding a Vulkan mapping. Track the separate compute pipeline refusals from the camera boot log.
5. Push every milestone with a DCO sign-off. Record the commit, test command, device identity, APK hash, and whether the result was installed or only built.

## Android signing

The public repository does not contain a keystore. The project signing material is stored in GitHub Actions encrypted secrets.

| Secret | Value |
| --- | --- |
| `ANDROID_KEYSTORE` | Base64-encoded `build/debug.keystore` |
| `ANDROID_KEYSTORE_PASSWORD` | Keystore password |
| `ANDROID_KEY_ALIAS` | Keystore alias |
| `ANDROID_KEY_PASSWORD` | Private-key password |

The configured keystore certificate fingerprint is `20:0B:F6:38:E1:CD:BB:45:87:58:CF:FC:74:26:9A:5F:88:DE:65:6D:6F:18:C1:47:F5:69:74:E8:5F:AD:95:52`. The alias is `debug`. The keystore bytes and passwords are intentionally absent from this document and from Git history.

The APK workflow requires all four secrets when a keystore is present. Pull requests from forks cannot read repository secrets. Local builds use `build/debug.keystore` and the Android debug defaults unless the four environment variables are set. The signing script now passes the alias and credentials explicitly to `apksigner`.

To rotate the key, replace all four repository secrets together, update the fingerprint in this document, run a workflow build, verify the APK certificate, and test installation over the previous package. A different certificate cannot update an existing installation without uninstalling it.

At handoff time, the repository Actions permission endpoint reported `enabled: true`, but GitHub returned HTTP 422 saying that Actions was disabled when a workflow dispatch was attempted. Check the repository Actions settings and run both `APK` and `Test` from `main` before relying on CI artifacts. The local APK build and `apksigner verify --verbose` check passed with the same keystore.

The installed Vivo test APK is local at `work/vivo/upstream-c53c65e/vivolab-288.apk` with SHA-256 `1ce330908f09617047283de2a0551f48d72d7291cc0dbf9f5cad1058121d92ff`. Its signature matches 287 and the installed APK hash matches this file. The previous DNS build remains at `work/vivo/pr-651/vivolab-287.apk` with SHA-256 `4d064aaddd6f3a1777e6950b369a01adcb75915d6f3dfcefc9da249d744717e5`. The pre-DNS comparison APK 284 is at `work/vivo/upstream-40abc64/vivolab-284.apk` with SHA-256 `003b1b543ec98778e243ca81eef9f95c39df428957dce2658aad3229bdf68454`. The previous 283 APK is at `work/vivo/upstream-a41ef4e/vivolab-283.apk` with SHA-256 `c83b0a7566696a27e15d27cc8329d16d8a30011329b6ca3b08e5c745e810ca0a`. The previous 282 camera APK is at `work/vivo/camera-shutter-a0a53aa/camera-native.apk` with SHA-256 `b9aced0bb1b9c7443b20a21d8d6bee5af70e70a4e37deafca4b1cf6f424c91ce`. Its `classes.dex` and `libidroidpanel.so` replace those of `work/vivo/render-pass-cache-f68dade/iosurface-fixed.apk`, SHA-256 `83ea93ce50bfce564f3f859c3ef5b84b20cedb1a9db4896a6bda2570311f510b`. The 282 baseline is at `work/vivo/blur-stages-bd9716d/translator-apk/vivolab-282.apk` with SHA-256 `60d5e00640fc86ddb49e6169d03f94bdc33699a9d7ed8cece57227566d3e3f7b`. The 281 comparison APK is at `work/vivo/upstream-45d4d35/vivolab-281.apk` with SHA-256 `7bb08aa420f3e29372d83cd33ed619ed99a20be1871cb1f6bdfc9963dd9d01a1`. These builds carry the Vivo test certificate with SHA-256 fingerprint `7B:9C:0C:D1:64:F1:54:E9:6A:5D:33:AD:86:62:E7:7D:CD:4F:3E:88:97:6C:C0:14:30:7E:70:D8:07:90:02:CA`.

## GitHub handoff checklist

- Repository `lejw0925/iDroid`, branch `main`.
- Latest handoff commit is pushed to the remote and carries a `Signed-off-by` trailer.
- `ANDROID_KEYSTORE`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, and `ANDROID_KEY_PASSWORD` are repository Actions secrets. Their values are not printed by the workflow.
- CI artifacts must be checked with `sha256sum` and `apksigner verify --verbose` before distribution.
- Do not upload the Vivo firmware archive, Apple libraries, shared caches, keys, or certificates as repository files or release assets.
