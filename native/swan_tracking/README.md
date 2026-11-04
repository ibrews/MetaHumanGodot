# Swan face and eye bridge

This optional GDExtension uses the app's existing Godot OpenXR instance and session.
It does not create a competing XR session or transmit data. `SwanTracking.get_snapshot()`
reports extension presence, function resolution, supported camera mode, creation/query
results, validity, raw weights, and sample age. A missing permission in Godot's list is
reported as **not reported**, not proof of missing hardware.
Permissions are requested once as a manifest batch, avoiding overlapping individual
dialogs. Godot's [Android permission utility](https://github.com/godotengine/godot/blob/4.7-stable/platform/android/java/lib/src/main/java/org/godotengine/godot/utils/PermissionsUtil.java)
collects declared dangerous permissions into that batch. Creation retries continue
after late grants; actual PICO permission UI remains a first-wear check.

The main scene requests permissions, defaults the PICO test build to Auto Live, and
routes valid camera weights to the existing ARKit baked shapes. Native PICO openness
has priority for lids. Combined gaze uses the existing EXT action and head-relative
eye-bone aim, with per-eye legacy gaze preferred when its flags and timestamp are valid.
Missing lower-face data automatically selects the existing local
microphone RMS/brightness approximation; this is not phoneme recognition or an
Audio2Face neural model. No input path claims wearer verification.

The status label is beside the avatar. `[swan-native]` and `[swan-live]` are log tags.
A 60-second, at-most-30-Hz JSONL capture starts when the app is first focused. It records
tracker values, validity, timing and selected sources, never audio or video. A bounded
queue moves JSON encoding and storage writes to a worker. The hand menu can start a
new recording. Files stay in app-private `user://swan-tracking-*.jsonl` storage.

## Sources and build inputs

- [PICO Native SDK 3.0.0 specification, section 12.10](https://lf3-static.bytednsdoc.com/obj/eden-cn/sliheh7phbozbps/NativeSDK/3.0.0/NativeSdkSpec.html#XR_PICO_eye_tracker):
  `XR_PICO_eye_tracker` provides openness, not gaze. Gaze uses EXT. The structs in
  `pico_eye.h` transcribe the published revision-1 ABI.
- [BD facial simulation specification](https://github.com/KhronosGroup/OpenXR-Docs/blob/main/specification/sources/chapters/extensions/bd/bd_facial_simulation.adoc):
  enumerate supported modes; use default camera mode; independently honor upper/lower
  validity. Face and microphone permissions are both required by this specification.
- [Godot Vendors source](https://github.com/GodotVR/godot_openxr_vendors/tree/b0654f162448ddf1519eb2826b5b69dda10900b9):
  PICO face export options declare permissions/metadata, but do not provide a BD
  tracker implementation. Its OpenXR headers define BD's distinct expression order.
  The Android face extension is a different provider.
- [Vendors issue 525](https://github.com/GodotVR/godot_openxr_vendors/issues/525#issuecomment-5414555031):
  maintainers recommend disabling eye-tracked foveation for a PICO runtime crash.
  That optional feature is disabled here; it is unrelated to sensing eye gaze.
- [godot-cpp](https://github.com/godotengine/godot-cpp/tree/e103d348c4b2d8df7b819126d855e19381cb9a87),
  API 4.7, matching the existing Godot 4.7 stable project/toolchain.
- [PICO's face documentation](https://developer.picoxr.com/document/unity/face-tracking/)
  and [PICO SDK source](https://github.com/Pico-Developer/PICO-Unity-Integration-SDK/tree/c93a59bab88d337fe0d54140499712897cedbe52)
  define the legacy 72-float layout and distinct PXR expression order (jaw index 7,
  compared with BD index 50). `PXR_EyeTracking.cs` documents the openness and gaze
  validity bits. Historical TestEyeSwan logs show head-relative vectors facing -Z.
- [ALVR compatibility implementation, PR 3349](https://github.com/alvr-org/ALVR/pull/3349)
  and its [pinned source](https://github.com/thoricelli/ALVR/blob/e1a7d3b51b93a564e11f483d892d7aca8d6d39a2/alvr/client_openxr/src/extra_extensions/face_tracking_phoenix.rs)
  establish the older callable PICO ABI. That PR is **unmerged** and targets older
  PICO 4 Pro/Enterprise runtimes; it does not prove Swan compatibility. The bridge
  probes it only on a PICO-identified runtime (name or PICO eye extension) with EXT
  enabled. Missing trackers or two seconds without valid modern samples allow the
  compatibility probe; missing EXT poses can request it too. A created but invalid
  BD tracker does not suppress legacy camera samples. Valid BD channels still win.
  It preserves other tracking-mode bits,
  clears lipsync mode bits, requires video-valid slot 1 and advancing timestamps for
  camera face, validates per-eye flags, and restores the prior mask at teardown.

Build with SCons from this directory, setting `GODOT_CPP` to that checkout,
`OPENXR_HEADERS` to the Vendors `thirdparty/openxr/include` directory, and
`ANDROID_HOME` to an installed SDK. Use a data-volume `TEMP`, `TMP` and `SCONS_CACHE`.

```text
python -m SCons platform=android arch=arm64 target=template_release api_version=4.7 build_profile=profile.json android_api_level=29 ndk_version=29.0.14206865 -j8
python -m SCons platform=windows arch=x86_64 target=template_debug api_version=4.7 build_profile=profile.json -j8
```

Generated native binaries go to `tracking/bin` and are deliberately not committed.
Keep the existing Vendors 5.1.0 addon and matching Android export template. Export
the separate **Swan Face Eyes Test** preset. Asset inputs remain bring-your-own,
as in the parent repository. Verify native library presence and APK manifest/signature.
Run `python native/swan_tracking/prepare_android.py` from the project before export.
It merges the metadata in `AndroidManifest.fragment.xml` inside the installed Android
template's application element for the legacy advanced-eye route. No Internet permission
is added. The test preset is signed with the locally configured debug key for sideloading.
For an export that must not query devices, temporarily set **all** Android presets'
`runnable` flags to `false` before launching the exporter, then restore them. Godot 4.7's
[exporter](https://github.com/godotengine/godot/blob/4.7-stable/platform/android/export/export_plugin.cpp)
starts ADB discovery whenever any preset is runnable; `--headless` alone does not disable it.

```text
Godot --headless --xr-mode off --path . --script res://scenes/test_swan_tracking.gd
Godot --headless --xr-mode off --path . --script res://scenes/test_hand_controls.gd
Godot --xr-mode off --path . --script res://scenes/test_swan_rig.gd -- output=/absolute/evidence/path
Godot --headless --xr-mode off --path . --script res://scenes/test_swan_recording.gd -- report=/absolute/evidence/recording.json
```

Hardware limitations remain explicit: no Swan runtime was queried during development.
The current firmware's supported extensions, actual permissions, tracker creation,
sensor correlation, latency and comfort require a wearer. Openness has no hardware
timestamp in PICO's public API; its displayed age measures successful queries.
Godot EXT poses also expose activity rather than a raw hardware sample timestamp.

The rig test uses the actual character, Mobile materials, mirrored head frame and
production face/lid/eye setters. The `before` image models the established missing
native-provider condition; it is not a captured headset frame or a historical APK
render. All test imagery is synthetic. `legacy_gaze` exercises independent eye
directions using the production process order after the character's own eye update.
The microphone case injects synthetic PCM into the same RMS/brightness inference
used by capture; it proves jaw motion and independent blinking, not hardware capture.
The separate recording test runs for 60 real seconds, reporting queue drops and
producer cost. Its desktop timing is not evidence of headset frame timing.
