# a4l-runtime-staging

One-time staging of the **a4l x86_64 runtime bundle** on a GitHub-hosted
x86_64 runner (`ubuntu-24.04`), instead of on a local aarch64 device.

It runs [`stage_a4l_runtime_x86_64.sh`](stage_a4l_runtime_x86_64.sh), which:

1. clones `android-4-linux/a4l`,
2. `repo sync`s the pinned AOSP `android-13.0.0_r84` tree and applies the
   a4l libcore / skia patches,
3. builds host ART, `framework-res` and the stamped a4l JNI libraries
   (`build-art-host`, `libacl_graphics_jni`, `libacl_gles_jni`, …),
4. stages and packs the runtime:

   - `runtime-x86_64.tar.zst`
   - `runtime-x86_64.bionic-offsets.h`

## Run

Actions → **stage-a4l-x86_64** → *Run workflow* (manual dispatch only).

Needs ~60–120 GB disk and can take hours (job timeout 360 min). Outputs are
preserved as a 7-day workflow artifact and uploaded to Google Drive.

## Google Drive upload

The Drive step uses rclone with the repo secret **`RCLONE_CONFIG`**: the full
`rclone.conf` for a `gdrive` remote (`type = drive`, `scope = drive`, OAuth
`token`, and `root_folder_id = 169FhS-NKU6hjR9vBFBFIZ8B1seJOFUT9`, the
*Teleprompter v2.0.0* folder). Files uploaded to `gdrive:` land directly in
that folder, where the hourly Teleprompter QA watchers pick them up.
