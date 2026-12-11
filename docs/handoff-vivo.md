# iDroid Vivo handoff

Updated 2026-12-11. The Android device is currently unavailable, so the live-device portion of the work is paused. The repository remains the source of truth for code, tests, measurements, and the next steps.

## Objective

Continue improving iDroid on the rooted Vivo V2419A. The target is a usable iOS 27.2.1 environment with complete GPU support, fewer runtime failures, no avoidable stalls or crashes, higher measured performance, and frame pacing as close as the device can sustain at 120 Hz.

The objective is still open. The last sustained measurement did not prove a stable 120 FPS or a 100x speedup. Do not report either target as achieved.

## Device and firmware

- Device V2419A, Vivo X200 Pro mini, Android 15, MT6991, Mali-G925-Immortalis MC12, vendor Vulkan r49p1.
- Guest firmware iOS 27.2.1, build 24B156, device identifier iPhone14,7.
- The prepared firmware archive was exported with root to `/data/local/tmp/idroid-firmware-backup/24B156-prepared.tar` on the Vivo. The last verified size was 22,601,470,464 bytes and the mode was 0600.
- Firmware binaries, shared caches, device trees, and extracted Apple material must stay off GitHub. Restore the archive to a replacement device only after checking its hash and available storage.

## Delivered code

The important milestones on `main` are listed below.

| Commit | Result |
| --- | --- |
| `2a74d27` | Recorded the Mali shared-buffer import limits. The tested driver did not provide a safe permanent zero-copy path for the guest's mappings. |
| `68a47d1` | Removed redundant in-pass framebuffer-fetch barriers for the two-subpass Vulkan path while preserving the required single-subpass barrier. |
| `031dea8` | Fixed IOSurface block cleanup ordering after a guest GPU context exits. |
| `c30ae79` | Added the opt-in `--log frame-stages` trace for input enqueue, guest swap stages, and host-clock correlation. |
| `HEAD` | Contains the current handoff and the GPU host diagnostic-lock ordering fix. |

The GPU tests covered triangle, compute, IOSurface readback, framebuffer fetch, surface cleanup, and concurrent context stress. The local full runtime suite had one pre-existing `one_path::the_product_sources_take_one_path_for_every_device` failure. Reproduce and classify it before calling the suite green.

## Last measured state

The combined Vivo build presented Home Screen swipes for 116.4 seconds at 112.8 FPS. The 95th-percentile interval was 16.6 ms. The longest interval was about 108 ms near the beginning. The device reached 87.2 °C and reported thermal throttling. The Android crash log was empty for that run.

Three idle-start captures showed that the first slow frame included a 34–54 ms gap between guest submissions and a further 19–20 ms GPU shared-event wait. The host present call returned within 1 ms. Eight temporary CPU utilization-floor comparisons did not remove the early 66 ms presentation gaps. The scheduling experiment restored the default settings after every run.

The remaining performance work should therefore use the stage trace before changing scheduling, Vulkan synchronization, or buffer ownership. A platform hint or CPU floor is not a substitute for a measured fix.

## Next plan after reconnecting a device

1. Verify the replacement target with `adb devices -l`, the model, Android version, package name, and display modes. Do not assume it is the same Vivo.
2. Rebuild `ikernel`, the GPU host, and the APK from the checked-out commit. Run `git diff --check` and keep the worktree clean before installing.
3. Run the host and guest GPU tests, including `gpu/tests/surface-close.sh` and the concurrent stress script. Run the full local runtime suite and record the known pre-existing failure separately.
4. Boot the prepared firmware with `--log frames`. Use `gpu/perf/drag.sh home 110` for a sustained presentation measurement.
5. For a focused cold-start or idle-start capture, add `--log frame-stages` to `files/ikernel.args`, collect Android input and SurfaceFlinger timestamps, then remove the option. Compare guest queue time, shared-event wait, host present return, and actual presentation time.
6. Only after a reproducible cause is isolated, make one code change. Repeat the same-device A/B test at both cool and throttled temperatures. Check pixels, release fences, surface reuse, crash logs, and frame percentiles.
7. Push every milestone with a DCO sign-off. Record the commit, test command, device identity, APK hash, and whether the result was installed or only built.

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

The final local APK check produced `build/apk/idroid.apk` with SHA-256 `2317a5f0f976f98000f8b9ca41ada6944bbce1cba36e7394000d163147aed81e` and the expected certificate fingerprint. The host did not have Go, so `scripts/build-apk.sh` reported that fwprep was omitted. Treat this as a signing and packaging smoke test, then use the full CI build for a distributable APK.

## GitHub handoff checklist

- Repository `lejw0925/iDroid`, branch `main`.
- Latest handoff commit is pushed to the remote and carries a `Signed-off-by` trailer.
- `ANDROID_KEYSTORE`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, and `ANDROID_KEY_PASSWORD` are repository Actions secrets. Their values are not printed by the workflow.
- CI artifacts must be checked with `sha256sum` and `apksigner verify --verbose` before distribution.
- Do not upload the Vivo firmware archive, Apple libraries, shared caches, keys, or certificates as repository files or release assets.
