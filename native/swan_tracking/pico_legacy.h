#pragma once
#include <openxr/openxr.h>
// Legacy ABI reference: ALVR PR #3349, author implementation at
// https://github.com/thoricelli/ALVR/blob/e1a7d3b51b93a564e11f483d892d7aca8d6d39a2/alvr/client_openxr/src/extra_extensions/face_tracking_phoenix.rs
// PXR expression ordering: https://developer.picoxr.com/document/unity/face-tracking/
// Optional functions are resolved only on an identified PICO runtime with EXT enabled.
struct SwanLegacyEyes {
    XrTime time;
    int32_t leftStatus, rightStatus, combinedStatus;
    float leftPoint[3], rightPoint[3], combinedPoint[3];
    float leftVector[3], rightVector[3], combinedVector[3];
    float leftOpenness, rightOpenness, leftPupil, rightPupil;
    float leftGuide[3], rightGuide[3], foveatedDirection[3];
    int32_t foveatedState;
};
struct SwanLegacyFace {
    XrTime time;
    float weights[72], videoValid[10], laughing, emotion[10];
    // Older PXR layouts include this reserved tail; retaining it is ABI-safe for both layouts.
    float reserved[128];
};
using SwanStartEye = XrResult (XRAPI_PTR *)(XrSession);
using SwanSetMode = XrResult (XRAPI_PTR *)(XrSession, uint64_t);
using SwanGetMode = XrResult (XRAPI_PTR *)(XrSession, uint64_t *);
using SwanGetLegacyEyes = XrResult (XRAPI_PTR *)(XrSession, XrTime, SwanLegacyEyes *);
using SwanGetLegacyFace = XrResult (XRAPI_PTR *)(XrSession, XrTime, int32_t, SwanLegacyFace *);
