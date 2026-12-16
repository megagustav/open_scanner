// ScannerCore: a small C interface to the Epson FastFoto FF-680W over USB.
//
// Wraps Epson's ES2Command (ESC/I-2) layer, LGPL-2.1+, see epson/COPYING.
// Settings that open_scanner never changes (600 dpi, 24-bit colour, gamma 1.8,
// auto crop, JPEG output) are fixed inside sc_scan().
#ifndef SCANNER_CORE_H
#define SCANNER_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    SC_OK = 0,
    SC_NOT_FOUND,      // no FF-680W on USB (unplugged or switched off)
    SC_BUSY,           // in use by another app, or still busy
    SC_NO_PAPER,       // nothing in the feeder
    SC_JAM,            // paper jam
    SC_DOUBLE_FEED,    // two photos went through together
    SC_COVER_OPEN,     // scanner cover is open
    SC_DISCONNECTED,   // unplugged or switched off during a scan
    SC_CANCELLED,      // sc_cancel() was called
    SC_FAILED,         // anything else; see the detail code
} sc_status;

typedef struct sc_scanner sc_scanner;

typedef struct {
    int sheet;            // 0-based photo number within this scan
    int is_back;          // the scanner's own side label (feed side, not content)
    int width, height;    // pixels
    const uint8_t* jpeg;  // JPEG bytes, valid only during the callback
    size_t length;
} sc_image;

typedef struct {
    int jpeg_quality;     // 1-100; open_scanner uses 100
    int duplex;           // 1 = both sides
    int skew_correction;  // 1 = straighten crooked photos (scanner crops to the straightened photo)
    int high_speed;       // 1 = the scanner's high-speed mode
} sc_settings;

// Called on a background thread for each side as it arrives. Also called, with jpeg NULL and length 0,
// when the scanner starts sending a photo's first side (the photo is being pulled in).
typedef void (*sc_image_callback)(void* context, const sc_image* image);

// Folder that contains Resources/Models/ModelInfo.json. Call once before sc_open.
void sc_set_resource_path(const char* path);

// Opens the first FF-680W found. Ends any stuck scanner session left by a crash.
sc_status sc_open(sc_scanner** out);
void sc_close(sc_scanner* scanner);

// 1 if a photo is in the feeder, 0 if not, -1 if unknown.
int sc_paper_loaded(sc_scanner* scanner);

// Scans everything in the feeder. Blocks until done; calls back per side.
sc_status sc_scan(sc_scanner* scanner, const sc_settings* settings,
                  sc_image_callback callback, void* context);

// The scanner's own check of its glass: 1 dirty (lines likely), 0 clean, -1 unknown. Call after a scan.
int sc_glass_dirty(sc_scanner* scanner);
// How sensitive that check is: 0 off, 1 low, 2 normal, -1 unknown.
int sc_glass_dirt_sensitivity(sc_scanner* scanner);
// Safe to call from another thread while sc_scan is running.
void sc_cancel(sc_scanner* scanner);

// Epson's own error code for the last failure (0 if none), for logs.
int sc_last_detail(sc_scanner* scanner);

const char* sc_status_text(sc_status status);

#ifdef __cplusplus
}
#endif
#endif
