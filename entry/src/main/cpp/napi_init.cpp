#include <cstdint>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

#include <napi/native_api.h>
#include <hilog/log.h>

#include "media_tool.h"
#include "media_scale.h"
#include "media_edit.h"
#include "frame_encoder.h"
#include "audio_peaks.h"
#include "native_selftest.h"

#define LOG_DOMAIN 0x3200
#define SHIYI_TAG "ShiYiNapi"

#define JOB_REMUX 0
#define JOB_TRANSCODE 1
#define JOB_MERGE 2
#define JOB_CONCAT 3
#define JOB_CONCAT_AUDIO 10
#define JOB_CONCAT_FILES 4
#define JOB_TRANSFORM 7
#define JOB_MIXAUDIO 5
#define JOB_SCALE 6
#define JOB_MASK 8
#define JOB_CROP 9

struct JobContext {
    int32_t type = JOB_REMUX;
    std::string srcPath;
    std::string audioPath;
    std::string dstPath;
    int64_t startMs = 0;
    int64_t endMs = 0;
    int32_t outFormat = 2;
    int32_t trackMode = 0;
    std::string ranges;
    int32_t rotateDeg = 0;
    int32_t mirrorH = 0;
    int32_t volumePct = 100;
    int32_t bgmVolumePct = 100;
    int32_t bgmFadeInMs = 0;
    int32_t bgmFadeOutMs = 0;
    int32_t speedPercent = 100;
    int32_t maskRotation = 0;
    int32_t maskMode = 0;
    int32_t maskStrength = 16;
    int32_t maskSrcW = 0;
    int32_t maskSrcH = 0;
    int32_t cropX = 0;
    int32_t cropY = 0;
    int32_t cropW = 0;
    int32_t cropH = 0;
    TranscodeOptions opts;
    std::string result;
    bool ok = false;

    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    napi_threadsafe_function tsfn = nullptr;
};

/* ---------------- 参数读取辅助 ---------------- */

static std::string GetStringArg(napi_env env, napi_value value)
{
    size_t len = 0;
    napi_get_value_string_utf8(env, value, nullptr, 0, &len);
    std::string out(len, '\0');
    napi_get_value_string_utf8(env, value, &out[0], len + 1, &len);
    out.resize(len);
    return out;
}

static void GetIntProp(napi_env env, napi_value obj, const char *name, int64_t &out)
{
    napi_value v;
    napi_valuetype t;
    if (napi_get_named_property(env, obj, name, &v) != napi_ok) {
        return;
    }
    if (napi_typeof(env, v, &t) != napi_ok || (t != napi_number)) {
        return;
    }
    napi_get_value_int64(env, v, &out);
}

static std::string GetStringProp(napi_env env, napi_value obj, const char *name)
{
    napi_value v;
    napi_valuetype t;
    if (napi_get_named_property(env, obj, name, &v) != napi_ok) {
        return "";
    }
    if (napi_typeof(env, v, &t) != napi_ok || t != napi_string) {
        return "";
    }
    return GetStringArg(env, v);
}

/* ---------------- 进度回调 ---------------- */

static void ProgressCallJs(napi_env env, napi_value jsCb, void *context, void *data)
{
    int32_t *p = static_cast<int32_t *>(data);
    if (env != nullptr && jsCb != nullptr && p != nullptr) {
        napi_value arg;
        napi_create_int32(env, *p, &arg);
        napi_value undef;
        napi_get_undefined(env, &undef);
        napi_call_function(env, undef, jsCb, 1, &arg, nullptr);
    }
    if (p != nullptr) {
        delete p;
    }
}

/* ---------------- 异步任务 ---------------- */

static void ExecuteJob(napi_env env, void *data)
{
    JobContext *job = static_cast<JobContext *>(data);
    ProgressFn fn = [job](int p) {
        if (job->tsfn != nullptr) {
            int32_t *v = new int32_t(p);
            napi_call_threadsafe_function(job->tsfn, v, napi_tsfn_nonblocking);
        }
    };

    if (job->type == JOB_REMUX) {
        job->result = RemuxMedia(job->srcPath, job->dstPath, job->startMs, job->endMs,
                                 job->outFormat, job->trackMode, fn, job->speedPercent);
    } else if (job->type == JOB_MERGE) {
        job->result = MergeMedia(job->srcPath, job->audioPath, job->dstPath, fn);
    } else if (job->type == JOB_CONCAT) {
        job->result = ConcatMedia(job->srcPath, job->dstPath, job->ranges, fn);
    } else if (job->type == JOB_CONCAT_AUDIO) {
        job->result = ConcatAudioExact(job->srcPath, job->dstPath, job->ranges, fn);
    } else if (job->type == JOB_CONCAT_FILES) {
        job->result = ConcatFiles(job->srcPath, job->dstPath, fn);
    } else if (job->type == JOB_TRANSFORM) {
        job->result = Mp4Transform(job->srcPath, job->dstPath, job->rotateDeg,
                                   job->mirrorH != 0, fn);
    } else if (job->type == JOB_MASK) {
        job->result = MaskVideo(job->srcPath, job->dstPath, job->ranges, job->maskRotation,
                                job->maskMode, job->maskStrength, job->opts.videoBitrate,
                                job->maskSrcW, job->maskSrcH, fn);
    } else if (job->type == JOB_SCALE) {
        job->result = ScaleVideo(job->srcPath, job->dstPath, job->opts.width, job->opts.height,
                                 job->opts.videoBitrate, fn);
    } else if (job->type == JOB_CROP) {
        job->result = CropVideo(job->srcPath, job->dstPath, job->cropX, job->cropY, job->cropW,
                                job->cropH, job->opts.width, job->opts.height,
                                job->opts.videoBitrate, fn);
    } else if (job->type == JOB_MIXAUDIO) {
        job->result = MixAudioMedia(job->srcPath, job->audioPath, job->dstPath, job->volumePct,
                                    job->bgmVolumePct, job->speedPercent, job->bgmFadeInMs,
                                    job->bgmFadeOutMs, fn);
    } else {
        job->result = TranscodeMedia(job->srcPath, job->dstPath, job->opts, fn);
    }
    job->ok = job->result.empty();
}

static void CompleteJob(napi_env env, napi_status status, void *data)
{
    JobContext *job = static_cast<JobContext *>(data);
    if (job->tsfn != nullptr) {
        napi_release_threadsafe_function(job->tsfn, napi_tsfn_release);
        job->tsfn = nullptr;
    }

    napi_value payload;
    napi_create_string_utf8(env, job->result.c_str(), NAPI_AUTO_LENGTH, &payload);
    if (job->ok) {
        napi_resolve_deferred(env, job->deferred, payload);
    } else {
        napi_reject_deferred(env, job->deferred, payload);
    }
    napi_delete_async_work(env, job->work);
    delete job;
}

static napi_value StartJob(napi_env env, JobContext *job, const char *name,
                           napi_value progressCb, bool hasProgress)
{
    napi_value promise;
    napi_create_promise(env, &job->deferred, &promise);

    if (hasProgress && progressCb != nullptr) {
        napi_value resourceName;
        napi_create_string_utf8(env, "shiyi_progress", NAPI_AUTO_LENGTH, &resourceName);
        napi_create_threadsafe_function(env, progressCb, nullptr, resourceName,
                                        0, 1, nullptr, nullptr, nullptr,
                                        ProgressCallJs, &job->tsfn);
    }

    napi_value workName;
    napi_create_string_utf8(env, name, NAPI_AUTO_LENGTH, &workName);
    napi_create_async_work(env, nullptr, workName, ExecuteJob, CompleteJob, job, &job->work);
    napi_queue_async_work(env, job->work);
    return promise;
}

/* ---------------- 对外接口 ---------------- */

static napi_value Probe(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value argv[1];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);

    std::string path = GetStringArg(env, argv[0]);
    std::string result = ProbeMedia(path);

    napi_value out;
    napi_create_string_utf8(env, result.c_str(), NAPI_AUTO_LENGTH, &out);
    return out;
}

static napi_value Remux(napi_env env, napi_callback_info info)
{
    size_t argc = 8;
    napi_value argv[8];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 6) {
        napi_value out;
        napi_create_string_utf8(env, "参数不足", NAPI_AUTO_LENGTH, &out);
        return out;
    }

    JobContext *job = new JobContext();
    job->type = JOB_REMUX;
    job->srcPath = GetStringArg(env, argv[0]);
    job->dstPath = GetStringArg(env, argv[1]);
    napi_get_value_int64(env, argv[2], &job->startMs);
    napi_get_value_int64(env, argv[3], &job->endMs);
    int32_t fmt = 2;
    napi_get_value_int32(env, argv[4], &fmt);
    job->outFormat = fmt;
    int32_t mode = 0;
    napi_get_value_int32(env, argv[5], &mode);
    job->trackMode = mode;

    napi_valuetype t = napi_undefined;
    bool hasProgress = false;
    if (argc >= 7) {
        napi_typeof(env, argv[6], &t);
        if (t == napi_function) {
            hasProgress = true;
        } else if (t == napi_number) {
            int32_t sp = 100;
            napi_get_value_int32(env, argv[6], &sp);
            job->speedPercent = sp;
        }
    }
    if (hasProgress && argc >= 8) {
        napi_valuetype t2 = napi_undefined;
        napi_typeof(env, argv[7], &t2);
        if (t2 == napi_number) {
            int32_t sp = 100;
            napi_get_value_int32(env, argv[7], &sp);
            job->speedPercent = sp;
        }
    }
    return StartJob(env, job, "shiyi_remux", hasProgress ? argv[6] : nullptr, hasProgress);
}

static napi_value Transcode(napi_env env, napi_callback_info info)
{
    size_t argc = 4;
    napi_value argv[4];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 3) {
        napi_value out;
        napi_create_string_utf8(env, "参数不足", NAPI_AUTO_LENGTH, &out);
        return out;
    }

    JobContext *job = new JobContext();
    job->type = JOB_TRANSCODE;
    job->srcPath = GetStringArg(env, argv[0]);
    job->dstPath = GetStringArg(env, argv[1]);

    int64_t width = 0;
    int64_t height = 0;
    int64_t vBitrate = 0;
    int64_t aBitrate = 0;
    int64_t outFormat = 2;
    GetIntProp(env, argv[2], "width", width);
    GetIntProp(env, argv[2], "height", height);
    GetIntProp(env, argv[2], "videoBitrate", vBitrate);
    GetIntProp(env, argv[2], "audioBitrate", aBitrate);
    GetIntProp(env, argv[2], "outFormat", outFormat);
    job->opts.width = static_cast<int32_t>(width);
    job->opts.height = static_cast<int32_t>(height);
    job->opts.videoBitrate = static_cast<int32_t>(vBitrate);
    job->opts.audioBitrate = static_cast<int32_t>(aBitrate);
    job->opts.outFormat = static_cast<int32_t>(outFormat);
    job->opts.videoMime = GetStringProp(env, argv[2], "videoMime");
    job->opts.audioMime = GetStringProp(env, argv[2], "audioMime");
    int64_t allowUp = 0;
    GetIntProp(env, argv[2], "allowUpscale", allowUp);
    job->opts.allowUpscale = allowUp != 0;

    napi_valuetype t = napi_undefined;
    bool hasProgress = false;
    if (argc >= 4) {
        napi_typeof(env, argv[3], &t);
        hasProgress = (t == napi_function);
    }
    return StartJob(env, job, "shiyi_transcode", argc >= 4 ? argv[3] : nullptr, hasProgress);
}

static napi_value Merge(napi_env env, napi_callback_info info)
{
    size_t argc = 4;
    napi_value argv[4];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 3) {
        napi_value out;
        napi_create_string_utf8(env, "参数不足", NAPI_AUTO_LENGTH, &out);
        return out;
    }

    JobContext *job = new JobContext();
    job->type = JOB_MERGE;
    job->srcPath = GetStringArg(env, argv[0]);
    job->audioPath = GetStringArg(env, argv[1]);
    job->dstPath = GetStringArg(env, argv[2]);

    napi_valuetype t = napi_undefined;
    bool hasProgress = false;
    if (argc >= 4) {
        napi_typeof(env, argv[3], &t);
        hasProgress = (t == napi_function);
    }
    return StartJob(env, job, "shiyi_merge", argc >= 4 ? argv[3] : nullptr, hasProgress);
}

static napi_value Concat(napi_env env, napi_callback_info info)
{
    size_t argc = 4;
    napi_value argv[4];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 3) {
        napi_value out;
        napi_create_string_utf8(env, "参数不足", NAPI_AUTO_LENGTH, &out);
        return out;
    }

    JobContext *job = new JobContext();
    job->type = JOB_CONCAT;
    job->srcPath = GetStringArg(env, argv[0]);
    job->dstPath = GetStringArg(env, argv[1]);
    job->ranges = GetStringArg(env, argv[2]);

    napi_valuetype t = napi_undefined;
    bool hasProgress = false;
    if (argc >= 4) {
        napi_typeof(env, argv[3], &t);
        hasProgress = (t == napi_function);
    }
    return StartJob(env, job, "shiyi_concat", argc >= 4 ? argv[3] : nullptr, hasProgress);
}

static napi_value ConcatAudioExactFn(napi_env env, napi_callback_info info)
{
    size_t argc = 4;
    napi_value argv[4];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 3) {
        napi_value out;
        napi_create_string_utf8(env, "参数不足", NAPI_AUTO_LENGTH, &out);
        return out;
    }
    JobContext *job = new JobContext();
    job->type = JOB_CONCAT_AUDIO;
    job->srcPath = GetStringArg(env, argv[0]);
    job->dstPath = GetStringArg(env, argv[1]);
    job->ranges = GetStringArg(env, argv[2]);
    napi_valuetype t = napi_undefined;
    bool hasProgress = false;
    if (argc >= 4) {
        napi_typeof(env, argv[3], &t);
        hasProgress = (t == napi_function);
    }
    return StartJob(env, job, "shiyi_concat_audio", argc >= 4 ? argv[3] : nullptr, hasProgress);
}

static napi_value ConcatFilesFn(napi_env env, napi_callback_info info)
{
    size_t argc = 4;
    napi_value argv[4];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 3) {
        napi_value out;
        napi_create_string_utf8(env, "参数不足", NAPI_AUTO_LENGTH, &out);
        return out;
    }

    JobContext *job = new JobContext();
    job->type = JOB_CONCAT_FILES;
    job->srcPath = GetStringArg(env, argv[0]);
    job->dstPath = GetStringArg(env, argv[1]);

    napi_valuetype t = napi_undefined;
    bool hasProgress = false;
    if (argc >= 4) {
        napi_typeof(env, argv[3], &t);
        hasProgress = (t == napi_function);
    }
    return StartJob(env, job, "shiyi_concat_files", argc >= 4 ? argv[3] : nullptr, hasProgress);
}

static napi_value ScaleVideoFn(napi_env env, napi_callback_info info)
{
    size_t argc = 6;
    napi_value argv[6];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 5) {
        napi_value out;
        napi_create_string_utf8(env, "参数不足", NAPI_AUTO_LENGTH, &out);
        return out;
    }

    JobContext *job = new JobContext();
    job->type = JOB_SCALE;
    job->srcPath = GetStringArg(env, argv[0]);
    job->dstPath = GetStringArg(env, argv[1]);
    int32_t w = 0;
    int32_t h = 0;
    int32_t br = 0;
    napi_get_value_int32(env, argv[2], &w);
    napi_get_value_int32(env, argv[3], &h);
    napi_get_value_int32(env, argv[4], &br);
    job->opts.width = w;
    job->opts.height = h;
    job->opts.videoBitrate = br;

    napi_valuetype t = napi_undefined;
    bool hasProgress = false;
    if (argc >= 6) {
        napi_typeof(env, argv[5], &t);
        hasProgress = (t == napi_function);
    }
    return StartJob(env, job, "shiyi_scale", argc >= 6 ? argv[5] : nullptr, hasProgress);
}


/* 裁剪画幅：cropVideo(src, dst, cx, cy, cw, ch, w, h, bitrate, progressCb?) → Promise */
static napi_value CropVideoFn(napi_env env, napi_callback_info info)
{
    size_t argc = 10;
    napi_value argv[10];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 9) {
        napi_value out;
        napi_create_string_utf8(env, "参数不足", NAPI_AUTO_LENGTH, &out);
        return out;
    }

    JobContext *job = new JobContext();
    job->type = JOB_CROP;
    job->srcPath = GetStringArg(env, argv[0]);
    job->dstPath = GetStringArg(env, argv[1]);
    int32_t v = 0;
    napi_get_value_int32(env, argv[2], &v);
    job->cropX = v;
    napi_get_value_int32(env, argv[3], &v);
    job->cropY = v;
    napi_get_value_int32(env, argv[4], &v);
    job->cropW = v;
    napi_get_value_int32(env, argv[5], &v);
    job->cropH = v;
    napi_get_value_int32(env, argv[6], &v);
    job->opts.width = v;
    napi_get_value_int32(env, argv[7], &v);
    job->opts.height = v;
    napi_get_value_int32(env, argv[8], &v);
    job->opts.videoBitrate = v;

    napi_valuetype t = napi_undefined;
    bool hasProgress = false;
    if (argc >= 10) {
        napi_typeof(env, argv[9], &t);
        hasProgress = (t == napi_function);
    }
    return StartJob(env, job, "shiyi_crop", argc >= 10 ? argv[9] : nullptr, hasProgress);
}

/* 去水印：mask(src, dst, rects, rotation, mode, strength, bitrate, srcW, srcH, progressCb?) → Promise */
static napi_value MaskFn(napi_env env, napi_callback_info info)
{
    size_t argc = 10;
    napi_value argv[10];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 9) {
        napi_value out;
        napi_create_string_utf8(env, "参数不足", NAPI_AUTO_LENGTH, &out);
        return out;
    }
    JobContext *job = new JobContext();
    job->type = JOB_MASK;
    job->srcPath = GetStringArg(env, argv[0]);
    job->dstPath = GetStringArg(env, argv[1]);
    job->ranges = GetStringArg(env, argv[2]);
    int32_t v = 0;
    napi_get_value_int32(env, argv[3], &v);
    job->maskRotation = v;
    v = 0;
    napi_get_value_int32(env, argv[4], &v);
    job->maskMode = v;
    v = 0;
    napi_get_value_int32(env, argv[5], &v);
    job->maskStrength = v;
    v = 0;
    napi_get_value_int32(env, argv[6], &v);
    job->opts.videoBitrate = v;
    v = 0;
    napi_get_value_int32(env, argv[7], &v);
    job->maskSrcW = v;
    v = 0;
    napi_get_value_int32(env, argv[8], &v);
    job->maskSrcH = v;

    napi_valuetype t = napi_undefined;
    bool hasProgress = false;
    if (argc >= 10) {
        napi_typeof(env, argv[9], &t);
        hasProgress = (t == napi_function);
    }
    return StartJob(env, job, "shiyi_mask", argc >= 10 ? argv[9] : nullptr, hasProgress);
}

static napi_value Cancel(napi_env env, napi_callback_info info)
{
    RequestCancel();
    napi_value out;
    napi_get_undefined(env, &out);
    return out;
}

/* 旋转/镜像：transform(src, dst, rotateDeg, mirror, progressCb?) → Promise */
static napi_value Transform(napi_env env, napi_callback_info info)
{
    size_t argc = 5;
    napi_value argv[5];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 4) {
        napi_value out;
        napi_create_string_utf8(env, "参数不足", NAPI_AUTO_LENGTH, &out);
        return out;
    }

    JobContext *job = new JobContext();
    job->type = JOB_TRANSFORM;
    job->srcPath = GetStringArg(env, argv[0]);
    job->dstPath = GetStringArg(env, argv[1]);
    int32_t deg = 0;
    napi_get_value_int32(env, argv[2], &deg);
    job->rotateDeg = deg;
    bool mirror = false;
    napi_get_value_bool(env, argv[3], &mirror);
    job->mirrorH = mirror ? 1 : 0;


    napi_valuetype t = napi_undefined;
    bool hasProgress = false;
    if (argc >= 5) {
        napi_typeof(env, argv[4], &t);
        hasProgress = (t == napi_function);
    }
    return StartJob(env, job, "shiyi_transform", hasProgress ? argv[4] : nullptr, hasProgress);
}

/* 音频重建：mixAudio(video, bgm, dst, volPct, bgmVolPct, speedPct, fadeInMs, fadeOutMs, progressCb?) → Promise */
static napi_value MixAudio(napi_env env, napi_callback_info info)
{
    size_t argc = 9;
    napi_value argv[9];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 6) {
        napi_value out;
        napi_create_string_utf8(env, "参数不足", NAPI_AUTO_LENGTH, &out);
        return out;
    }

    JobContext *job = new JobContext();
    job->type = JOB_MIXAUDIO;
    job->srcPath = GetStringArg(env, argv[0]);
    job->audioPath = GetStringArg(env, argv[1]);
    job->dstPath = GetStringArg(env, argv[2]);
    int32_t vp = 100;
    napi_get_value_int32(env, argv[3], &vp);
    job->volumePct = vp;
    int32_t bp = 100;
    napi_get_value_int32(env, argv[4], &bp);
    job->bgmVolumePct = bp;
    int32_t sp = 100;
    napi_get_value_int32(env, argv[5], &sp);
    job->speedPercent = sp;
    int32_t fi = 0;
    if (argc >= 7 && argv[6] != nullptr) {
        napi_valuetype t6 = napi_undefined;
        napi_typeof(env, argv[6], &t6);
        if (t6 == napi_number) {
            napi_get_value_int32(env, argv[6], &fi);
        }
    }
    job->bgmFadeInMs = fi < 0 ? 0 : fi;
    int32_t fo = 0;
    if (argc >= 8 && argv[7] != nullptr) {
        napi_valuetype t7 = napi_undefined;
        napi_typeof(env, argv[7], &t7);
        if (t7 == napi_number) {
            napi_get_value_int32(env, argv[7], &fo);
        }
    }
    job->bgmFadeOutMs = fo < 0 ? 0 : fo;

    napi_valuetype t = napi_undefined;
    bool hasProgress = false;
    if (argc >= 9) {
        napi_typeof(env, argv[8], &t);
        hasProgress = (t == napi_function);
    }
    return StartJob(env, job, "shiyi_mixaudio", hasProgress ? argv[8] : nullptr, hasProgress);
}

static napi_value Reset(napi_env env, napi_callback_info info)
{
    ClearCancel();
    napi_value out;
    napi_get_undefined(env, &out);
    return out;
}

static napi_value Version(napi_env env, napi_callback_info info)
{
    napi_value out;
    napi_create_string_utf8(env, "1.0.0", NAPI_AUTO_LENGTH, &out);
    return out;
}


/* ---------------- 逐帧编码（叠加层烧录用） ---------------- */

static napi_value EncStart(napi_env env, napi_callback_info info)
{
    size_t argc = 5;
    napi_value argv[5];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int64_t w = 0, h = 0, fps = 30, br = 0;
    napi_get_value_int64(env, argv[0], &w);
    napi_get_value_int64(env, argv[1], &h);
    napi_get_value_int64(env, argv[2], &fps);
    napi_get_value_int64(env, argv[3], &br);
    std::string dst = GetStringArg(env, argv[4]);
    std::string r = FrameEncStart(static_cast<int32_t>(w), static_cast<int32_t>(h),
                                  static_cast<int32_t>(fps), static_cast<int32_t>(br), dst);
    napi_value out;
    napi_create_string_utf8(env, r.c_str(), NAPI_AUTO_LENGTH, &out);
    return out;
}

static napi_value EncPush(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value argv[2];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    void *data = nullptr;
    size_t blen = 0;
    napi_valuetype ty = napi_undefined;
    napi_typeof(env, argv[0], &ty);
    if (ty == napi_object) {
        napi_status rs = napi_get_arraybuffer_info(env, argv[0], &data, &blen);
        if (rs != napi_ok || data == nullptr) {
            napi_value v;
            if (napi_get_named_property(env, argv[0], "buffer", &v) == napi_ok) {
                napi_get_typedarray_info(env, argv[0], nullptr, &blen, &data, nullptr, nullptr);
                if (data == nullptr) {
                    napi_get_arraybuffer_info(env, v, &data, &blen);
                }
            }
        }
    }
    int64_t pts = 0;
    napi_get_value_int64(env, argv[1], &pts);
    std::string r = FrameEncPush(static_cast<const uint8_t *>(data), pts);
    napi_value out;
    napi_create_string_utf8(env, r.c_str(), NAPI_AUTO_LENGTH, &out);
    return out;
}

static napi_value EncFinish(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value argv[1];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    double fps = 0;
    if (argc >= 1) {
        napi_get_value_double(env, argv[0], &fps);
    }
    std::string r = FrameEncFinish(fps);
    napi_value out;
    napi_create_string_utf8(env, r.c_str(), NAPI_AUTO_LENGTH, &out);
    return out;
}

static napi_value EncAbort(napi_env env, napi_callback_info info)
{
    FrameEncAbort();
    napi_value out;
    napi_get_undefined(env, &out);
    return out;
}

/* ---------------- 原生自测 ---------------- */

static napi_value SelfTestFn(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value argv[1];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    std::string dir = argc >= 1 ? GetStringArg(env, argv[0]) : "/data/storage/el2/base/temp";
    std::string r = NativeSelfTest(dir);
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, SHIYI_TAG,
                 "selftest result: %{public}s", r.empty() ? "pass" : r.c_str());
    napi_value out;
    napi_create_string_utf8(env, r.c_str(), NAPI_AUTO_LENGTH, &out);
    return out;
}

/* ---------------- 模块注册 ---------------- */


static napi_value AudioPeaksFn(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value argv[2];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    std::string path = GetStringArg(env, argv[0]);
    int64_t buckets = 400;
    napi_get_value_int64(env, argv[1], &buckets);
    std::vector<int32_t> peaks;
    std::string err;
    AudioPeaks(path, static_cast<int32_t>(buckets), peaks, err);
    napi_value arr;
    napi_create_array_with_length(env, peaks.size(), &arr);
    for (size_t i = 0; i < peaks.size(); i++) {
        napi_value v;
        napi_create_int32(env, peaks[i], &v);
        napi_set_element(env, arr, static_cast<uint32_t>(i), v);
    }
    return arr;
}

static napi_value Init(napi_env env, napi_value exports)
{
    napi_property_descriptor desc[] = {
        {"probe", nullptr, Probe, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"remux", nullptr, Remux, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"transcode", nullptr, Transcode, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"merge", nullptr, Merge, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"concat", nullptr, Concat, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"concatAudioExact", nullptr, ConcatAudioExactFn, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"concatFiles", nullptr, ConcatFilesFn, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"transform", nullptr, Transform, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"maskVideo", nullptr, MaskFn, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"scaleVideo", nullptr, ScaleVideoFn, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"cropVideo", nullptr, CropVideoFn, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"mixAudio", nullptr, MixAudio, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"cancel", nullptr, Cancel, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"reset", nullptr, Reset, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"version", nullptr, Version, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"encStart", nullptr, EncStart, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"encPush", nullptr, EncPush, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"encFinish", nullptr, EncFinish, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"encAbort", nullptr, EncAbort, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"audioPeaks", nullptr, AudioPeaksFn, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"selftest", nullptr, SelfTestFn, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, SHIYI_TAG, "shiyi native module loaded");
    return exports;
}

static napi_module g_module = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "entry",
    .nm_priv = nullptr,
    .reserved = {0},
};

extern "C" __attribute__((constructor)) void RegisterModule(void)
{
    napi_module_register(&g_module);
}
