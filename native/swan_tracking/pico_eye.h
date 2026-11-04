#pragma once
#include <openxr/openxr.h>
// PICO Native SDK 3.0.0, XR_PICO_eye_tracker revision 1, section 12.10.
// This extension exposes openness ONLY. Gaze is XR_EXT_eye_gaze_interaction.
// https://lf3-static.bytednsdoc.com/obj/eden-cn/sliheh7phbozbps/NativeSDK/3.0.0/NativeSdkSpec.html#XR_PICO_eye_tracker
XR_DEFINE_HANDLE(XrEyeTrackerPICO)
constexpr XrStructureType SWAN_EYE_CREATE = (XrStructureType)1010006001;
constexpr XrStructureType SWAN_EYE_DATA_INFO = (XrStructureType)1010006002;
constexpr XrStructureType SWAN_EYE_TRACKER_DATA = (XrStructureType)1010006003;
constexpr XrStructureType SWAN_EYE_DATA = (XrStructureType)1010006004;
struct XrEyeTrackerCreateInfoPICO { XrStructureType type; const void *next; };
struct XrEyeTrackerDataInfoPICO { XrStructureType type; const void *next; };
struct XrEyeDataPICO { XrStructureType type; void *next; float openness; };
struct XrEyeTrackerDataPICO { XrStructureType type; void *next; XrEyeDataPICO leftEyeData; XrEyeDataPICO rightEyeData; };
using PFN_xrCreateEyeTrackerPICO = XrResult (XRAPI_PTR *)(XrSession, const XrEyeTrackerCreateInfoPICO *, XrEyeTrackerPICO *);
using PFN_xrDestroyEyeTrackerPICO = XrResult (XRAPI_PTR *)(XrEyeTrackerPICO);
using PFN_xrGetEyeDataPICO = XrResult (XRAPI_PTR *)(XrEyeTrackerPICO, const XrEyeTrackerDataInfoPICO *, XrEyeTrackerDataPICO *);
