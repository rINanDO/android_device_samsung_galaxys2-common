/*
 * SPDX-FileCopyrightText: 2026 The LineageOS Project
 * SPDX-License-Identifier: Apache-2.0
 */

/*
 * libfmjni backend for the Silicon Labs Si4709 behind Samsung's
 * /dev/fmradio driver (Galaxy S2). The driver takes and returns
 * frequencies in 10 kHz units; the app uses MHz (float) and, for the
 * scan list, 100 kHz units. The tuner's audio goes to LINE1 of the
 * codec, which the audio HAL exposes as the FM tuner input.
 */

#define LOG_TAG "FmSi4709"

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

#include <atomic>
#include <mutex>

#include <jni.h>
#include <log/log.h>

#define Si4709_IOC_MAGIC 0xFA
#define Si4709_IOC_POWERUP _IO(Si4709_IOC_MAGIC, 0)
#define Si4709_IOC_POWERDOWN _IO(Si4709_IOC_MAGIC, 1)
#define Si4709_IOC_BAND_SET _IOW(Si4709_IOC_MAGIC, 2, int)
#define Si4709_IOC_CHAN_SPACING_SET _IOW(Si4709_IOC_MAGIC, 3, int)
#define Si4709_IOC_CHAN_SELECT _IOW(Si4709_IOC_MAGIC, 4, uint32_t)
#define Si4709_IOC_CHAN_GET _IOR(Si4709_IOC_MAGIC, 5, uint32_t)
#define Si4709_IOC_SEEK_UP _IOR(Si4709_IOC_MAGIC, 6, uint32_t)
#define Si4709_IOC_SEEK_DOWN _IOR(Si4709_IOC_MAGIC, 7, uint32_t)
#define Si4709_IOC_VOLEXT_DISB _IO(Si4709_IOC_MAGIC, 14)
#define Si4709_IOC_VOLUME_SET _IOW(Si4709_IOC_MAGIC, 15, uint8_t)
#define Si4709_IOC_MUTE_ON _IO(Si4709_IOC_MAGIC, 17)
#define Si4709_IOC_MUTE_OFF _IO(Si4709_IOC_MAGIC, 18)
#define Si4709_IOC_STEREO_SET _IO(Si4709_IOC_MAGIC, 20)

struct radio_data_t {
    uint16_t rdsa, rdsb, rdsc, rdsd;
    uint8_t curr_rssi;
    uint32_t curr_channel;
    uint8_t blera, blerb, blerc, blerd;
};
#define Si4709_IOC_RDS_DATA_GET _IOR(Si4709_IOC_MAGIC, 22, struct radio_data_t)
#define Si4709_IOC_RDS_ENABLE _IO(Si4709_IOC_MAGIC, 23)
#define Si4709_IOC_RDS_DISABLE _IO(Si4709_IOC_MAGIC, 24)

#define BAND_87500_108000_kHz 1
#define CHAN_SPACING_100_kHz 10

/* Must match FmService */
#define RDS_EVENT_PROGRAMNAME 0x0008
#define RDS_EVENT_LAST_RADIOTEXT 0x0040

#define SCAN_MAX 64
/* Block error rate per block: 0 none, 1 = 1-2 corrected, 2 = 3-5 corrected, 3 = bad */
#define BLER_OK 1

static int sFd = -1;
static std::mutex sLock;  /* the driver serialises ioctls, but not our RDS state */
static std::atomic<bool> sStopScan(false);

static struct {
    char ps[8], psShown[8];
    uint8_t psMask;
    char rt[64], rtShown[64];
    uint64_t rtMask;
    int rtLen, rtShownLen;
    int rtAb;
} sRds;

static void resetRds() {
    memset(&sRds, 0, sizeof(sRds));
    sRds.rtAb = -1;
}

/* app MHz -> driver 10 kHz units, rounded to the 100 kHz raster */
static uint32_t toDriver(float mhz) {
    return ((uint32_t)(mhz * 10.0f + 0.5f)) * 10;
}

static jboolean openDev(JNIEnv*, jobject) {
    if (sFd < 0) sFd = open("/dev/fmradio", O_RDWR | O_CLOEXEC);
    if (sFd < 0) ALOGE("open /dev/fmradio: %s", strerror(errno));
    return sFd >= 0;
}

static jboolean closeDev(JNIEnv*, jobject) {
    if (sFd >= 0) close(sFd);
    sFd = -1;
    return JNI_TRUE;
}

static bool tuneTo(uint32_t f) {
    if (ioctl(sFd, Si4709_IOC_CHAN_SELECT, &f) < 0) {
        ALOGE("tune %u: %s", f, strerror(errno));
        return false;
    }
    std::lock_guard<std::mutex> l(sLock);
    resetRds();
    return true;
}

static jboolean powerUp(JNIEnv* env, jobject thiz, jfloat freq) {
    int band = BAND_87500_108000_kHz, spacing = CHAN_SPACING_100_kHz;
    uint8_t vol = 15;

    if (sFd < 0 && !openDev(env, thiz)) return JNI_FALSE;
    if (ioctl(sFd, Si4709_IOC_POWERUP) < 0) {
        ALOGE("power up: %s", strerror(errno));
        return JNI_FALSE;
    }
    ioctl(sFd, Si4709_IOC_BAND_SET, &band);
    ioctl(sFd, Si4709_IOC_CHAN_SPACING_SET, &spacing);
    ioctl(sFd, Si4709_IOC_VOLEXT_DISB);
    ioctl(sFd, Si4709_IOC_VOLUME_SET, &vol);
    ioctl(sFd, Si4709_IOC_STEREO_SET);
    if (!tuneTo(toDriver(freq))) return JNI_FALSE;
    ioctl(sFd, Si4709_IOC_MUTE_OFF);
    ALOGI("powered up at %.1f MHz", freq);
    return JNI_TRUE;
}

static jboolean powerDown(JNIEnv*, jobject, jint) {
    if (sFd < 0) return JNI_TRUE;
    ioctl(sFd, Si4709_IOC_RDS_DISABLE);
    ioctl(sFd, Si4709_IOC_MUTE_ON);
    return ioctl(sFd, Si4709_IOC_POWERDOWN) < 0 ? JNI_FALSE : JNI_TRUE;
}

static jboolean tune(JNIEnv*, jobject, jfloat freq) {
    return sFd >= 0 && tuneTo(toDriver(freq));
}

static jfloat seek(JNIEnv*, jobject, jfloat freq, jboolean isUp) {
    uint32_t f = 0;

    if (sFd < 0 || !tuneTo(toDriver(freq))) return freq;
    if (ioctl(sFd, isUp ? Si4709_IOC_SEEK_UP : Si4709_IOC_SEEK_DOWN, &f) < 0 || f == 0) {
        /* nothing found: stay where we were */
        tuneTo(toDriver(freq));
        return freq;
    }
    std::lock_guard<std::mutex> l(sLock);
    resetRds();
    return f / 100.0f;
}

static jshortArray autoScan(JNIEnv* env, jobject) {
    jshort list[SCAN_MAX];
    int n = 0;
    uint32_t f, last = 0;

    if (sFd < 0) return nullptr;
    sStopScan = false;
    tuneTo(toDriver(87.5f));
    /* The driver seeks with wrap-around: stop once it comes back down */
    while (n < SCAN_MAX && !sStopScan) {
        f = 0;
        if (ioctl(sFd, Si4709_IOC_SEEK_UP, &f) < 0 || f == 0 || f <= last) break;
        list[n++] = (jshort)(f / 10);
        last = f;
    }
    ALOGI("scan found %d stations%s", n, sStopScan ? " (stopped)" : "");
    if (n == 0) return nullptr;
    jshortArray arr = env->NewShortArray(n);
    if (arr) env->SetShortArrayRegion(arr, 0, n, list);
    return arr;
}

static jboolean stopScan(JNIEnv*, jobject) {
    sStopScan = true;
    return JNI_TRUE;
}

static jint setRds(JNIEnv*, jobject, jboolean on) {
    if (sFd < 0) return 0;
    {
        std::lock_guard<std::mutex> l(sLock);
        resetRds();
    }
    return ioctl(sFd, on ? Si4709_IOC_RDS_ENABLE : Si4709_IOC_RDS_DISABLE) < 0 ? 0 : 1;
}

static void putRt(int pos, uint8_t c) {
    if (pos >= 64) return;
    if (c == 0x0d) {
        sRds.rtLen = pos;
        return;
    }
    sRds.rt[pos] = (c >= 0x20 && c < 0x7f) ? c : ' ';
}

static int decodeGroup(const radio_data_t& g) {
    int events = 0;
    int type = g.rdsb >> 12, versionB = (g.rdsb >> 11) & 1;

    if (g.blerb > BLER_OK || g.blerd > BLER_OK) return 0;

    if (type == 0) {
        int seg = g.rdsb & 3;
        uint8_t a = g.rdsd >> 8, b = g.rdsd & 0xff;
        sRds.ps[seg * 2] = (a >= 0x20 && a < 0x7f) ? a : ' ';
        sRds.ps[seg * 2 + 1] = (b >= 0x20 && b < 0x7f) ? b : ' ';
        sRds.psMask |= 1 << seg;
        if (sRds.psMask == 0xf) {
            if (memcmp(sRds.ps, sRds.psShown, 8)) {
                memcpy(sRds.psShown, sRds.ps, 8);
                events |= RDS_EVENT_PROGRAMNAME;
            }
            sRds.psMask = 0;
        }
    } else if (type == 2) {
        int seg = g.rdsb & 0xf, ab = (g.rdsb >> 4) & 1;
        if (!versionB && g.blerc > BLER_OK) return 0;
        if (ab != sRds.rtAb) {
            /* the station started a new text */
            memset(sRds.rt, ' ', sizeof(sRds.rt));
            sRds.rtMask = 0;
            sRds.rtLen = versionB ? 32 : 64;
            sRds.rtAb = ab;
        }
        if (versionB) {
            putRt(seg * 2, g.rdsd >> 8);
            putRt(seg * 2 + 1, g.rdsd & 0xff);
        } else {
            putRt(seg * 4, g.rdsc >> 8);
            putRt(seg * 4 + 1, g.rdsc & 0xff);
            putRt(seg * 4 + 2, g.rdsd >> 8);
            putRt(seg * 4 + 3, g.rdsd & 0xff);
        }
        sRds.rtMask |= 1ULL << seg;
        int perSeg = versionB ? 2 : 4;
        int segs = (sRds.rtLen + perSeg - 1) / perSeg;
        uint64_t need = segs >= 64 ? ~0ULL : (1ULL << segs) - 1;
        if (segs > 0 && (sRds.rtMask & need) == need) {
            int len = sRds.rtLen;
            while (len > 0 && sRds.rt[len - 1] == ' ') len--;
            if (len > 0 && (len != sRds.rtShownLen || memcmp(sRds.rt, sRds.rtShown, len))) {
                memcpy(sRds.rtShown, sRds.rt, len);
                sRds.rtShownLen = len;
                events |= RDS_EVENT_LAST_RADIOTEXT;
            }
        }
    }
    return events;
}

static jshort readRds(JNIEnv*, jobject) {
    radio_data_t g;
    int events = 0;

    if (sFd < 0) return 0;
    std::lock_guard<std::mutex> l(sLock);
    /* ~11 groups/s arrive; the app polls every 500 ms; the driver keeps 50 */
    for (int i = 0; i < 50; i++) {
        memset(&g, 0, sizeof(g));
        if (ioctl(sFd, Si4709_IOC_RDS_DATA_GET, &g) < 0) break;
        events |= decodeGroup(g);
    }
    return (jshort)events;
}

static jbyteArray getPs(JNIEnv* env, jobject) {
    std::lock_guard<std::mutex> l(sLock);
    jbyteArray arr = env->NewByteArray(8);
    if (arr) env->SetByteArrayRegion(arr, 0, 8, (const jbyte*)sRds.psShown);
    return arr;
}

static jbyteArray getLrText(JNIEnv* env, jobject) {
    std::lock_guard<std::mutex> l(sLock);
    jbyteArray arr = env->NewByteArray(sRds.rtShownLen);
    if (arr) env->SetByteArrayRegion(arr, 0, sRds.rtShownLen, (const jbyte*)sRds.rtShown);
    return arr;
}

static jshort activeAf(JNIEnv*, jobject) {
    return 0;  /* no alternative-frequency switching */
}

static jint setMute(JNIEnv*, jobject, jboolean mute) {
    if (sFd < 0) return -1;
    return ioctl(sFd, mute ? Si4709_IOC_MUTE_ON : Si4709_IOC_MUTE_OFF) < 0 ? -1 : 0;
}

static jint isRdsSupport(JNIEnv*, jobject) {
    return 1;
}

static jint switchAntenna(JNIEnv*, jobject, jint antenna) {
    /* The headset cable is the only antenna: 0 = long (headset) antenna */
    return antenna == 0 ? 0 : 2;
}

static const JNINativeMethod gMethods[] = {
        {"openDev", "()Z", (void*)openDev},
        {"closeDev", "()Z", (void*)closeDev},
        {"powerUp", "(F)Z", (void*)powerUp},
        {"powerDown", "(I)Z", (void*)powerDown},
        {"tune", "(F)Z", (void*)tune},
        {"seek", "(FZ)F", (void*)seek},
        {"autoScan", "()[S", (void*)autoScan},
        {"stopScan", "()Z", (void*)stopScan},
        {"setRds", "(Z)I", (void*)setRds},
        {"readRds", "()S", (void*)readRds},
        {"getPs", "()[B", (void*)getPs},
        {"getLrText", "()[B", (void*)getLrText},
        {"activeAf", "()S", (void*)activeAf},
        {"setMute", "(Z)I", (void*)setMute},
        {"isRdsSupport", "()I", (void*)isRdsSupport},
        {"switchAntenna", "(I)I", (void*)switchAntenna},
};

jint JNI_OnLoad(JavaVM* jvm, void*) {
    JNIEnv* env = nullptr;

    if (jvm->GetEnv((void**)&env, JNI_VERSION_1_4) != JNI_OK) return -1;
    jclass cls = env->FindClass("com/android/fmradio/FmNative");
    if (!cls || env->RegisterNatives(cls, gMethods, sizeof(gMethods) / sizeof(gMethods[0])) < 0) {
        ALOGE("registering FmNative failed");
        return -1;
    }
    resetRds();
    return JNI_VERSION_1_4;
}
