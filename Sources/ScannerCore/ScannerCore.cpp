// ScannerCore: C interface over Epson's ES2Command layer. See include/ScannerCore.h.
#include "ScannerCore.h"

#include "Include/ES2Command/ES2CommandAPI.h"
#include "Include/ES2Command/ESCommandProperties.h"
#include "Include/ES2Command/ESPropertyKeys.h"
#include "Include/ES2Command/IESScannedImage.h"
#include "Include/ES2Command/IESScanner.h"
#include "CommonUtility/ESResultString.h"
#include "CommonUtility/utils/ESBuffer.h"
#include "CommonUtility/utils/ESJsonUtils.h"

#include <libusb.h>
#include <sys/stat.h>

#include <atomic>
#include <condition_variable>
#include <cstdlib>
#include <mutex>
#include <string>

namespace {

const uint16_t kEpsonVendor = 0x04B8;
const uint16_t kFF680WProduct = 0x016B;

std::string g_install_path;
std::string g_work_path;

sc_status statusFor(ESErrorCode code) {
    switch (code) {
    case kESErrorNoError: return SC_OK;
    case kESErrorDeviceInUse:
    case kESErrorDeviceInBusy: return SC_BUSY;
    case kESErrorPaperEmpty: return SC_NO_PAPER;
    case kESErrorPaperJam:
    case kESErrorPaperRemoveError: return SC_JAM;
    case kESErrorPaperDoubleFeed:
    case kESErrorPaperDoubleFeed2: return SC_DOUBLE_FEED;
    case kESErrorCoverOpen: return SC_COVER_OPEN;
    case kESErrorDataSendFailure:
    case kESErrorDataReceiveFailure: return SC_DISCONNECTED;
    default: return SC_FAILED;
    }
}

bool scannerOnUSB() {
    libusb_context* ctx = nullptr;
    if (libusb_init(&ctx) != 0) return true;  // can't tell; let Open decide
    libusb_device** list = nullptr;
    ssize_t n = libusb_get_device_list(ctx, &list);
    bool found = false;
    for (ssize_t i = 0; i < n && !found; i++) {
        libusb_device_descriptor d;
        if (libusb_get_device_descriptor(list[i], &d) == 0)
            found = d.idVendor == kEpsonVendor && d.idProduct == kFF680WProduct;
    }
    if (list) libusb_free_device_list(list, 1);
    libusb_exit(ctx);
    return found;
}

struct Delegate : IESScannerDelegate {
    std::mutex mtx;
    std::condition_variable cv;
    bool done = false;
    sc_status result = SC_OK;
    ESErrorCode detail = kESErrorNoError;
    int sideCount = 0;
    int started = 0;  // sides the scanner has started sending
    sc_image_callback callback = nullptr;
    void* context = nullptr;

    void finish(sc_status s, ESErrorCode code) {
        std::lock_guard<std::mutex> lock(mtx);
        if (done) return;
        done = true;
        result = s;
        detail = code;
        cv.notify_all();
    }

    void CALLBACK ScannerDidScanToScannedImage(IESScanner*, IESScannedImage* img) override {
        ES_CMN_FUNCS::BUFFER::CESHeapBuffer buf;
        img->ReadDataToEnd(buf);
        int n = sideCount++;
        sc_image out;
        out.is_back = img->GetSurfaceType() == kESSurfaceTypeBackSide;
        out.sheet = n / 2;  // duplex: two sides per photo; fixed up by the caller for simplex
        out.width = (int)img->GetWidth();
        out.height = (int)img->GetHeight();
        out.jpeg = (const uint8_t*)buf.GetConstBufferPtr();
        out.length = buf.GetLength();
        if (callback) callback(context, &out);
    }
    // The scanner starts sending a side: on the first side of a photo, say a photo is coming.
    void CALLBACK ScannerWillScanToScannedImage(IESScanner*, IESScannedImage*) override {
        int n = started++;
        if (n % 2 != 0 || !callback) return;  // duplex: two sides per photo
        sc_image out = {};
        out.sheet = n / 2;
        out.jpeg = nullptr;
        out.length = 0;
        callback(context, &out);
    }
    void CALLBACK ScannerDidCompleteScanningWithError(IESScanner*, ESErrorCode err) override { finish(statusFor(err), err); }
    void CALLBACK ScannerDidInterruptScanningWithError(IESScanner*, ESErrorCode err) override { finish(statusFor(err), err); }
    void CALLBACK ScannerDidCancelScanning(IESScanner*) override { finish(SC_CANCELLED, kESErrorNoError); }
    void CALLBACK ScannerDidEncounterDeviceCommunicationError(IESScanner*, ESErrorCode err) override { finish(SC_DISCONNECTED, err); }
    void CALLBACK ScannerDidDisconnect(IESScanner*) override { finish(SC_DISCONNECTED, kESErrorNoError); }

    // Not used by open_scanner.
    void CALLBACK ScannerWillBeginContinuousScanning(IESScanner*) override {}
    void CALLBACK ScannerDidEndContinuousScanning(IESScanner*) override {}
    void CALLBACK ScannerWillCancelScanning(IESScanner*) override {}
    void CALLBACK ScannerWillWarmUp(IESScanner*) override {}
    void CALLBACK ScannerDidWarmUp(IESScanner*) override {}
    void CALLBACK NetworkScannerDidRequestStartScanning(IESScanner*) override {}
    void CALLBACK NetworkScannerDidRequestStopScanning(IESScanner*) override {}
    void CALLBACK NetworkScannerDidReceiveServerError(IESScanner*) override {}
    BOOL CALLBACK NetworkScannerShouldPreventTimeout(IESScanner*) override { return FALSE; }
    void CALLBACK NetworkScannerDidTimeout(IESScanner*) override {}
    void CALLBACK ScannerIsReservedByHost(IESScanner*, const ES_CHAR*) override {}
    void CALLBACK ScannerDidPressButton(UInt8) override {}
    void CALLBACK ScannerDidRequestStop(IESScanner*) override {}
    void CALLBACK ScannerDidRequestPushScanConnection(IESScanner*) override {}
    void CALLBACK ScannerDidNotifyStatusChange(IESScanner*) override {}
};

}  // namespace

struct sc_scanner {
    IESScanner* es = nullptr;
    Delegate delegate;
    std::atomic<ESErrorCode> lastDetail{kESErrorNoError};
};

extern "C" {

const char* sc_install_path(void) { return g_install_path.c_str(); }

const char* sc_work_path(void) {
    if (g_work_path.empty()) {
        const char* tmp = getenv("TMPDIR");
        g_work_path = std::string(tmp ? tmp : "/tmp/");
        if (g_work_path.back() != '/') g_work_path += '/';
        g_work_path += "open_scanner";
    }
    mkdir(g_work_path.c_str(), 0700);  // Epson rejects scan settings whose work folder doesn't exist
    return g_work_path.c_str();
}

void sc_set_resource_path(const char* path) {
    g_install_path = path ? path : "";
    if (!g_install_path.empty() && g_install_path.back() != '/') g_install_path += '/';
}

sc_status sc_open(sc_scanner** out) {
    *out = nullptr;
    // libusb prints warnings to stderr by default; keep quiet unless USBTRACE is set.
    if (!getenv("USBTRACE")) libusb_set_option(nullptr, LIBUSB_OPTION_LOG_LEVEL, LIBUSB_LOG_LEVEL_NONE);
    if (!scannerOnUSB()) return SC_NOT_FOUND;

    auto* s = new sc_scanner();
    ESErrorCode err = ESCreateScanner(kESCommandTypeESCI2, &s->es);
    if (err || !s->es) { delete s; return SC_FAILED; }
    s->es->SetDelegate(&s->delegate);

    ESDictionary cnct, root;
    cnct[ES_CNCT_KEY_TYPE] = (ESNumber)kESConnectionLocal;
    cnct[ES_CNCT_KEY_VID] = (ESNumber)kEpsonVendor;
    cnct[ES_CNCT_KEY_PID] = (ESNumber)kFF680WProduct;
    root[ES_CNCT_KEY_ROOT] = cnct;
    ESString json;
    ES_CMN_FUNCS::JSON::DictionaryToJSON(root, json);

    if ((err = s->es->SetConnection(json.c_str())) == kESErrorNoError) err = s->es->Open();
    if (err) {
        s->es->DestroyInstance();
        delete s;
        // The scanner is on USB but won't open: another app has it.
        return err == kESErrorDeviceOpenError ? SC_BUSY : statusFor(err);
    }
    *out = s;
    return SC_OK;
}

void sc_close(sc_scanner* s) {
    if (!s) return;
    s->es->Close();
    s->es->DestroyInstance();
    delete s;
}

int sc_paper_loaded(sc_scanner* s) {
    CESResultString v;
    if (s->es->GetValueForKey(kESDocumentLoaded, &v)) return -1;
    std::string json = v.Get();
    if (json.find("true") != std::string::npos) return 1;
    if (json.find("false") != std::string::npos) return 0;
    return -1;
}

// Reads one number from the JSON Epson's layer returns for a key ({"key":{"int":N}} or similar).
static int numberForKey(sc_scanner* s, ES_CHAR_CPTR key) {
    if (!s) return -1;
    CESResultString v;
    if (s->es->GetValueForKey(key, &v)) return -1;
    std::string json = v.Get();
    size_t i = json.find_first_of("0123456789", json.find(':'));
    if (i == std::string::npos) return -1;
    return std::atoi(json.c_str() + i);
}

int sc_glass_dirty(sc_scanner* s) {
    int v = numberForKey(s, kESSensorGlassStatus);
    return v < 0 ? -1 : (v == kESSensorGlassDirty ? 1 : 0);
}

int sc_glass_dirt_sensitivity(sc_scanner* s) { return numberForKey(s, kESSensorGlassDirtSensitivity); }

sc_status sc_scan(sc_scanner* s, const sc_settings* settings, sc_image_callback callback, void* context) {
    int quality = settings && settings->jpeg_quality >= 1 && settings->jpeg_quality <= 100 ? settings->jpeg_quality : 100;
    bool duplex = settings ? settings->duplex != 0 : true;
    bool skew = settings ? settings->skew_correction != 0 : true;
    bool fast = settings ? settings->high_speed != 0 : false;

    std::string json = std::string("{")
        + "\"functionalUnitType\":{\"int\":2},"          // feeder
        + "\"xResolution\":{\"int\":600},\"yResolution\":{\"int\":600},"
        + "\"colorFormat\":{\"int\":1800},"              // 24-bit RGB
        + "\"gammaMode\":{\"int\":4},"                   // gamma 1.8
        + "\"duplex\":{\"boolean\":" + (duplex ? "true" : "false") + "},"
        + "\"autoCropping\":{\"boolean\":true},"
        + "\"skewCorrection\":{\"boolean\":" + (skew ? "true" : "false") + "},"
        + "\"imageFormat\":{\"int\":1},"                 // JPEG
        + "\"JPEGQuality\":{\"int\":" + std::to_string(quality) + "},"
        + "\"scanningMode\":{\"int\":" + (fast ? "1" : "0") + "},"  // 0 normal, 1 high speed
        + "\"workFolder\":{\"string\":\"" + sc_work_path() + "\"}"
        + "}";

    Delegate& d = s->delegate;
    {
        std::lock_guard<std::mutex> lock(d.mtx);
        d.done = false;
        d.result = SC_OK;
        d.detail = kESErrorNoError;
        d.sideCount = 0;
        d.started = 0;
        d.callback = callback;
        d.context = context;
    }
    if (sc_paper_loaded(s) == 0) return SC_NO_PAPER;
    ESErrorCode err = s->es->SetValuesWithJSON(json.c_str());
    if (err == kESErrorNoError) err = s->es->ScanInBackground();
    if (err) {
        s->lastDetail = err;
        return statusFor(err);
    }
    std::unique_lock<std::mutex> lock(d.mtx);
    d.cv.wait(lock, [&] { return d.done; });
    s->lastDetail = d.detail;
    return d.result;
}

void sc_cancel(sc_scanner* s) {
    if (s && s->es) s->es->Cancel();
}

int sc_last_detail(sc_scanner* s) { return s ? (int)s->lastDetail.load() : 0; }

const char* sc_status_text(sc_status status) {
    switch (status) {
    case SC_OK: return "OK";
    case SC_NOT_FOUND: return "Scanner not found. Is it plugged in and switched on?";
    case SC_BUSY: return "Scanner is busy or in use by another app.";
    case SC_NO_PAPER: return "No photo in the feeder.";
    case SC_JAM: return "Paper jam. Open the scanner and remove the photo.";
    case SC_DOUBLE_FEED: return "Two photos went through together. Feed them again.";
    case SC_COVER_OPEN: return "The scanner cover is open.";
    case SC_DISCONNECTED: return "Lost the connection to the scanner.";
    case SC_CANCELLED: return "Scan cancelled.";
    case SC_FAILED: return "The scan failed.";
    }
    return "Unknown status.";
}

}  // extern "C"
