#include "pico_eye.h"
#include "pico_legacy.h"
#include <godot_cpp/godot.hpp>
#include <godot_cpp/classes/open_xr_extension_wrapper.hpp>
#include <godot_cpp/classes/open_xrapi_extension.hpp>
#include <godot_cpp/classes/engine.hpp>
#include <godot_cpp/classes/os.hpp>
#include <godot_cpp/classes/time.hpp>
#include <godot_cpp/variant/utility_functions.hpp>
#include <cmath>
#include <mutex>
#include <vector>
using namespace godot;

class SwanTracking : public OpenXRExtensionWrapper {
    GDCLASS(SwanTracking, OpenXRExtensionWrapper)
    std::mutex mutex;
    bool bd = false, pico = false, ext = false, focused = false;
    XrSession session = XR_NULL_HANDLE;
    XrFaceTrackerBD face = XR_NULL_HANDLE;
    XrEyeTrackerPICO eyes = XR_NULL_HANDLE;
    PFN_xrEnumerateFacialSimulationModesBD enumerate_modes = nullptr;
    PFN_xrCreateFaceTrackerBD create_face = nullptr;
    PFN_xrDestroyFaceTrackerBD destroy_face = nullptr;
    PFN_xrGetFacialSimulationDataBD sample_face = nullptr;
    PFN_xrCreateEyeTrackerPICO create_eyes = nullptr;
    PFN_xrDestroyEyeTrackerPICO destroy_eyes = nullptr;
    PFN_xrGetEyeDataPICO sample_eyes = nullptr;
    Dictionary state;
    uint64_t retry_at = 0, face_at = 0, eye_at = 0;
    uint64_t face_lower_grace_at = 0, eye_grace_at = 0;
    XrTime face_time = 0;
    bool face_fns = false, eye_fns = false;
    SwanStartEye legacy_start = nullptr;
    SwanSetMode legacy_set = nullptr;
    SwanGetMode legacy_get = nullptr;
    SwanGetLegacyEyes legacy_eyes = nullptr;
    SwanGetLegacyFace legacy_face = nullptr;
    bool legacy_started = false, legacy_mask_saved = false;
    bool legacy_face_requested = false, legacy_gaze_requested = false;
    uint64_t legacy_old_mask = 0, legacy_face_at = 0, legacy_eye_at = 0;
    XrTime legacy_face_time = 0, legacy_eye_time = 0;
    static uint64_t now() { return Time::get_singleton()->get_ticks_msec(); }
    template<class T> bool resolve(T &fn, const char *name) {
        fn = reinterpret_cast<T>(get_openxr_api()->get_instance_proc_addr(name));
        state[String(name)] = fn != nullptr;
        return fn != nullptr;
    }
    void try_create() {
        if (!focused || !session || now() < retry_at) return;
        retry_at = now() + 2000; // Late grants retry; never spin or recreate a live tracker.
        state["granted_permissions"] = OS::get_singleton()->get_granted_permissions();
        if (pico && eye_fns && !eyes) {
            XrEyeTrackerCreateInfoPICO ci{SWAN_EYE_CREATE, nullptr};
            const XrResult r = create_eyes(session, &ci, &eyes);
            state["eye_create_result"] = int(r);
            if (r != XR_SUCCESS) eyes = XR_NULL_HANDLE;
            else eye_grace_at = now();
        }
        if (bd && face_fns && !face) {
            uint32_t count = 0;
            XrResult r = enumerate_modes(session, 0, &count, nullptr);
            state["face_modes_result"] = int(r);
            if (r == XR_SUCCESS && count > 0 && count < 64) {
                std::vector<XrFacialSimulationModeBD> modes(count);
                r = enumerate_modes(session, count, &count, modes.data());
                state["face_modes_result"] = int(r);
                Array available; bool camera_mode = false;
                if (r == XR_SUCCESS && count <= modes.size()) {
                    for (uint32_t i = 0; i < count; ++i) {
                        available.append(int(modes[i]));
                        camera_mode |= modes[i] == XR_FACIAL_SIMULATION_MODE_DEFAULT_BD;
                    }
                }
                state["face_modes"] = available;
                state["face_camera_mode_supported"] = camera_mode;
                // Never label audio/hybrid simulation as real camera face data.
                if (camera_mode) {
                    XrFaceTrackerCreateInfoBD ci{XR_TYPE_FACE_TRACKER_CREATE_INFO_BD, nullptr, XR_FACIAL_SIMULATION_MODE_DEFAULT_BD};
                    r = create_face(session, &ci, &face);
                    state["face_create_result"] = int(r);
                    if (r != XR_SUCCESS) face = XR_NULL_HANDLE;
                    else face_lower_grace_at = now();
                }
            }
        }
        // A handle alone is not evidence of usable samples. Give modern routes
        // two seconds to produce data before probing the older sensor interface.
        const bool need_face = !face || now() - face_lower_grace_at > 2000;
        const bool need_eye = !eyes || now() - eye_grace_at > 2000 || legacy_gaze_requested;
        if ((need_face || need_eye) && (!legacy_started || (need_face && !legacy_face_requested && legacy_face))
                && legacy_start && legacy_set && legacy_get) {
            uint64_t current = 0;
            XrResult r = legacy_get(session, &current);
            state["legacy_get_mode_result"] = int(r);
            if (r == XR_SUCCESS) {
                if (!legacy_mask_saved) { legacy_old_mask = current; legacy_mask_saved = true; }
                r = legacy_started ? XR_SUCCESS : legacy_start(session);
                state["legacy_start_result"] = int(r);
                if (r == XR_SUCCESS) {
                    // Preserve existing mode flags; request camera face, never lipsync flags.
                    const bool request_face = need_face && legacy_face;
                    const uint64_t desired = (current & ~uint64_t(0x2100)) | uint64_t(4) | (request_face ? uint64_t(8) : 0);
                    r = legacy_set(session, desired);
                    state["legacy_set_mode_result"] = int(r);
                    legacy_started = r == XR_SUCCESS;
                    if (legacy_started) legacy_face_requested |= request_face;
                }
            }
        }
    }
protected:
    static void _bind_methods() {
        ClassDB::bind_method(D_METHOD("get_snapshot"), &SwanTracking::get_snapshot);
        ClassDB::bind_method(D_METHOD("request_legacy_gaze"), &SwanTracking::request_legacy_gaze);
    }
public:
    void request_legacy_gaze() {
        std::lock_guard<std::mutex> guard(mutex); legacy_gaze_requested = true;
    }
    Dictionary _get_requested_extensions(uint64_t) override {
        Dictionary d;
        d["XR_BD_facial_simulation"] = uint64_t(&bd);
        d["XR_PICO_eye_tracker"] = uint64_t(&pico);
        d["XR_EXT_eye_gaze_interaction"] = uint64_t(&ext);
        return d;
    }
    void _on_instance_created(uint64_t) override {
        std::lock_guard<std::mutex> guard(mutex);
        state["bd_extension"] = bd; state["pico_eye_extension"] = pico; state["ext_gaze_extension"] = ext;
        if (bd) {
            face_fns = resolve(enumerate_modes, "xrEnumerateFacialSimulationModesBD");
            face_fns &= resolve(create_face, "xrCreateFaceTrackerBD");
            face_fns &= resolve(destroy_face, "xrDestroyFaceTrackerBD");
            face_fns &= resolve(sample_face, "xrGetFacialSimulationDataBD");
        }
        if (pico) {
            eye_fns = resolve(create_eyes, "xrCreateEyeTrackerPICO");
            eye_fns &= resolve(destroy_eyes, "xrDestroyEyeTrackerPICO");
            eye_fns &= resolve(sample_eyes, "xrGetEyeDataPICO");
        }
        auto instance_props = reinterpret_cast<PFN_xrGetInstanceProperties>(get_openxr_api()->get_instance_proc_addr("xrGetInstanceProperties"));
        XrInstanceProperties props{XR_TYPE_INSTANCE_PROPERTIES};
        if (instance_props && instance_props((XrInstance)get_openxr_api()->get_instance(), &props) == XR_SUCCESS) {
            String runtime(props.runtimeName);
            state["runtime"] = runtime;
            const String name = runtime.to_lower();
            const bool identified_pico = pico || name.contains("pico") || name.begins_with("pxr");
            state["legacy_probe_allowed"] = ext && identified_pico;
            if (ext && identified_pico) {
                resolve(legacy_start, "xrStartEyeTrackingPICO");
                resolve(legacy_set, "xrSetTrackingModePICO");
                resolve(legacy_get, "xrGetTrackingModePICO");
                resolve(legacy_eyes, "xrGetEyeTrackingDataPICO");
                resolve(legacy_face, "xrGetFaceTrackingDataPICO");
            }
        }
        UtilityFunctions::print("[swan-native] extensions=", state);
    }
    void _on_session_created(uint64_t p_session) override {
        std::lock_guard<std::mutex> guard(mutex); session = (XrSession)p_session; retry_at = 0;
        // System ID is only guaranteed after system selection, not at instance-created.
        // Query exactly this extension's property, no unrelated foveation chain.
        auto props = reinterpret_cast<PFN_xrGetSystemProperties>(get_openxr_api()->get_instance_proc_addr("xrGetSystemProperties"));
        if (bd && props) {
            XrSystemFacialSimulationPropertiesBD f{XR_TYPE_SYSTEM_FACIAL_SIMULATION_PROPERTIES_BD};
            XrSystemProperties p{XR_TYPE_SYSTEM_PROPERTIES, &f};
            XrResult r = props((XrInstance)get_openxr_api()->get_instance(), get_openxr_api()->get_system_id(), &p);
            state["face_support_result"] = int(r);
            if (r == XR_SUCCESS) state["face_system_supported"] = bool(f.supportsFaceTracking);
        }
    }
    void _on_state_focused() override {
        std::lock_guard<std::mutex> guard(mutex); focused = true; retry_at = 0;
        face_lower_grace_at = eye_grace_at = now();
        try_create();
    }
    void _on_state_visible() override { std::lock_guard<std::mutex> guard(mutex); focused = false; }
    void _on_state_synchronized() override { std::lock_guard<std::mutex> guard(mutex); focused = false; }
    void _on_state_stopping() override { std::lock_guard<std::mutex> guard(mutex); focused = false; }
    void _on_session_destroyed() override {
        std::lock_guard<std::mutex> guard(mutex);
        if (face && destroy_face) destroy_face(face);
        if (eyes && destroy_eyes) destroy_eyes(eyes);
        if (legacy_mask_saved && legacy_set && session) legacy_set(session, legacy_old_mask);
        legacy_started = legacy_mask_saved = false;
        legacy_face_requested = legacy_gaze_requested = false;
        face_lower_grace_at = eye_grace_at = 0;
        legacy_face_at = legacy_eye_at = 0; legacy_face_time = legacy_eye_time = 0;
        face = XR_NULL_HANDLE; eyes = XR_NULL_HANDLE; session = XR_NULL_HANDLE; focused = false;
        face_at = eye_at = 0; face_time = 0;
    }
    void _on_instance_destroyed() override {
        std::lock_guard<std::mutex> guard(mutex);
        bd = pico = ext = face_fns = eye_fns = false; state.clear();
        legacy_start = nullptr; legacy_set = nullptr; legacy_get = nullptr;
        legacy_eyes = nullptr; legacy_face = nullptr;
    }
    void _on_process() override {
        std::lock_guard<std::mutex> guard(mutex);
        state["face_upper_valid"] = false; state["face_lower_valid"] = false; state["eye_valid"] = false;
        state["legacy_face_valid"] = false; state["legacy_eye_valid"] = false;
        state["legacy_gaze_valid"] = false;
        if (!focused || !session) return;
        try_create();
        const XrTime predicted = get_openxr_api()->get_predicted_display_time();
        if (face && predicted > 0) {
            float weights[XR_FACE_EXPRESSION_COUNT_BD] = {};
            XrFacialSimulationDataGetInfoBD info{XR_TYPE_FACIAL_SIMULATION_DATA_GET_INFO_BD, nullptr, predicted};
            XrFacialSimulationDataBD data{XR_TYPE_FACIAL_SIMULATION_DATA_BD, nullptr, XR_FACE_EXPRESSION_COUNT_BD, weights};
            XrResult r = sample_face(face, &info, &data);
            state["face_sample_result"] = int(r); state["face_time_ns"] = int64_t(data.time);
            bool finite = true; PackedFloat32Array raw;
            for (float w : weights) { raw.append(w); finite &= std::isfinite(w); }
            state["face_weights"] = raw;
            // No stale/frozen packet can keep the sensor path alive. Never infer validity from nonzero weights.
            const bool valid = r == XR_SUCCESS && finite && data.time > 0 && data.time >= face_time
                && std::abs(predicted - data.time) <= 250000000;
            if (valid && data.time != face_time && (data.isUpperFaceDataValid || data.isLowerFaceDataValid)) {
                if (data.isLowerFaceDataValid) face_lower_grace_at = now();
                face_at = now(); face_time = data.time;
            }
            state["face_upper_valid"] = valid && data.isUpperFaceDataValid;
            state["face_lower_valid"] = valid && data.isLowerFaceDataValid;
        }
        if (eyes) {
            XrEyeTrackerDataInfoPICO info{SWAN_EYE_DATA_INFO, nullptr};
            XrEyeTrackerDataPICO data{SWAN_EYE_TRACKER_DATA, nullptr, {SWAN_EYE_DATA, nullptr, NAN}, {SWAN_EYE_DATA, nullptr, NAN}};
            XrResult r = sample_eyes(eyes, &info, &data);
            state["eye_sample_result"] = int(r);
            float l = data.leftEyeData.openness, rr = data.rightEyeData.openness;
            bool valid = r == XR_SUCCESS && std::isfinite(l) && std::isfinite(rr) && l >= 0 && l <= 1 && rr >= 0 && rr <= 1;
            state["eye_valid"] = valid;
            if (valid) {
                eye_at = eye_grace_at = now(); state["openness_left"] = l; state["openness_right"] = rr;
            }
        }
        if (legacy_started && predicted > 0) {
            if (legacy_face_requested && legacy_face) {
                SwanLegacyFace data{};
                const XrResult r = legacy_face(session, predicted, 0, &data);
                state["legacy_face_sample_result"] = int(r);
                state["legacy_face_time_raw"] = int64_t(data.time);
                PackedFloat32Array raw, validity; bool finite = true;
                for (float w : data.weights) { raw.append(w); finite &= std::isfinite(w); }
                for (float v : data.videoValid) validity.append(v);
                state["legacy_face_weights"] = raw; state["legacy_video_valid"] = validity;
                // The reference implementation observed slot 0 stuck at 1. Require
                // slot 1 (camera input) before accepting any legacy face channels.
                bool valid = r == XR_SUCCESS && finite && data.time > 0 && data.time >= legacy_face_time && data.videoValid[1] == 1.0f;
                if (valid && data.time != legacy_face_time) { legacy_face_at = now(); legacy_face_time = data.time; }
                state["legacy_face_valid"] = valid;
                state["legacy_upper_valid"] = valid && data.videoValid[0] == 1.0f;
                state["legacy_lower_valid"] = valid && data.videoValid[1] == 1.0f;
            }
            if (legacy_eyes) {
                SwanLegacyEyes data{};
                const XrResult r = legacy_eyes(session, predicted, &data);
                state["legacy_eye_sample_result"] = int(r);
                state["legacy_eye_time_raw"] = int64_t(data.time);
                state["legacy_left_flags"] = data.leftStatus; state["legacy_right_flags"] = data.rightStatus;
                PackedFloat32Array raw;
                for (float v : data.leftVector) raw.append(v);
                for (float v : data.rightVector) raw.append(v);
                for (float v : data.combinedVector) raw.append(v);
                state["legacy_gaze_vectors"] = raw;
                const float l = data.leftOpenness, rr = data.rightOpenness;
                auto direction_valid = [](const float *v) {
                    float length = v[0]*v[0] + v[1]*v[1] + v[2]*v[2];
                    return std::isfinite(length) && length > 0.25f && length < 2.25f && v[2] < -0.1f;
                };
                // PXR's primary SDK documents EyeGazeVectorValid = 1 << 8.
                // Existing TestEyeSwan recordings confirm these per-eye vectors face -Z.
                bool gaze_valid = r == XR_SUCCESS && data.time > 0 && data.time >= legacy_eye_time
                    && (data.leftStatus & 256) && (data.rightStatus & 256)
                    && direction_valid(data.leftVector) && direction_valid(data.rightVector);
                // PXR eye pose status bit 2 is openness validity. A failed query cannot manufacture a blink.
                bool valid = r == XR_SUCCESS && data.time > 0 && data.time >= legacy_eye_time
                    && (data.leftStatus & 4) && (data.rightStatus & 4)
                    && std::isfinite(l) && std::isfinite(rr) && l >= 0 && l <= 1 && rr >= 0 && rr <= 1;
                if ((valid || gaze_valid) && data.time != legacy_eye_time) { legacy_eye_at = now(); legacy_eye_time = data.time; }
                state["legacy_eye_valid"] = valid;
                state["legacy_gaze_valid"] = gaze_valid;
                state["legacy_openness_left"] = l; state["legacy_openness_right"] = rr;
            }
        }
    }
    Dictionary get_snapshot() {
        std::lock_guard<std::mutex> guard(mutex);
        Dictionary out = state.duplicate(true);
        out["focused"] = focused; out["face_created"] = face != XR_NULL_HANDLE; out["eye_created"] = eyes != XR_NULL_HANDLE;
        out["face_age_ms"] = face_at ? int64_t(now() - face_at) : int64_t(-1);
        out["eye_age_ms"] = eye_at ? int64_t(now() - eye_at) : int64_t(-1);
        out["eye_age_kind"] = "successful_query; API has no hardware timestamp";
        out["legacy_started"] = legacy_started;
        out["legacy_face_requested"] = legacy_face_requested;
        out["legacy_gaze_requested"] = legacy_gaze_requested;
        out["legacy_face_age_ms"] = legacy_face_at ? int64_t(now() - legacy_face_at) : int64_t(-1);
        out["legacy_eye_age_ms"] = legacy_eye_at ? int64_t(now() - legacy_eye_at) : int64_t(-1);
        return out;
    }
};
static SwanTracking *tracker = nullptr;
static void initialize(ModuleInitializationLevel level) {
    if (level == MODULE_INITIALIZATION_LEVEL_SCENE) {
        GDREGISTER_CLASS(SwanTracking);
        tracker = memnew(SwanTracking);
        tracker->register_extension_wrapper();
        Engine::get_singleton()->register_singleton("SwanTracking", tracker);
    }
}
static void terminate(ModuleInitializationLevel level) {
    if (level == MODULE_INITIALIZATION_LEVEL_SCENE && tracker) {
        Engine::get_singleton()->unregister_singleton("SwanTracking");
        // OpenXRAPI owns registered wrappers and deletes them during its own shutdown.
        tracker = nullptr;
    }
}
extern "C" GDExtensionBool GDE_EXPORT swan_tracking_init(GDExtensionInterfaceGetProcAddress addr, GDExtensionClassLibraryPtr lib, GDExtensionInitialization *init) {
    GDExtensionBinding::InitObject obj(addr, lib, init);
    obj.register_initializer(initialize); obj.register_terminator(terminate);
    obj.set_minimum_library_initialization_level(MODULE_INITIALIZATION_LEVEL_SCENE);
    return obj.init();
}
