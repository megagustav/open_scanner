# Changes to Epson Scan 2

These files come from **Epson Scan 2 for Linux 6.7.70.0** (`epsonscan2-6.7.70.0-1.src.tar.gz`), © SEIKO EPSON CORPORATION, licensed under the GNU Lesser General Public License 2.1 or later (see `COPYING`; third-party notices in `THIRD_PARTY_LICENSES.txt`).

Only the ES2Command (ESC/I-2 scanner protocol) layer and the utilities it needs are included. open_scanner modified them as follows.

## macOS build fixes
- `TARGET_OS_EMBEDDED` checks: `!defined(TARGET_OS_EMBEDDED)` changed to `!(defined(TARGET_OS_EMBEDDED) && TARGET_OS_EMBEDDED)` (and the matching `||` and `#elif` forms). macOS defines the macro as 0. Affects `CommonUtility/DbgLog.cpp`, `DbgLog.h`, `utils/Utilities.h`, `utils/PathUtils.cpp`, `ES2Command/Src/Command/ModelInfo.cpp`, `ES2Command/Src/Interface/interfaceFactory.cpp`, `Platform.h`.
- `ES2Command/Src/Utils/ESAccessor.h`: copy constructor bug `m_func(rhs.func)` fixed to `m_func(rhs.m_func)`.
- `Platform.cpp`: `pthread_tryjoin_np` (Linux only) replaced with `pthread_join`; thread handles checked with `!threadID` and reset to 0.
- `ES2Command/Src/Command/Base/CommandBase.cpp`: random bytes from `arc4random_buf` on Apple platforms instead of the Linux `getrandom` syscall.
- `ES2Command/Src/Interface/interfaceFactory.cpp`: the network/IPC interface (which needs Epson's closed plugin) is removed; those paths return `nullptr`.
- `Include/Config.h`: install and work folders are no longer fixed at build time; `EPSON_INSTALL_PATH` and `EPSON_WORK_PATH` call `sc_install_path()` and `sc_work_path()`, set by ScannerCore at run time.

## USB fixes (`ES2Command/Src/Interface/usb/usbInterfaceImpl.cpp`)
- On open: clear halts on both bulk endpoints, drain any stale data from the scanner, then send `FIN` to end an ESC/I-2 session left open by an earlier crash, and drain its reply. Without this, a scanner left mid-session answers `UNKN` or overruns.
- Reads: only whole USB packets (1024 bytes) are requested and any extra bytes are buffered for the next read. Asking for a larger block made reads wait for the full 20 s timeout.
- Default USB timeout 20 s.
- Optional logging of USB traffic to stderr when the `USBTRACE` environment variable is set.
- libusb log level 0 (was 3) unless `USBTRACE` is set; it printed a warning for every expected read timeout.
