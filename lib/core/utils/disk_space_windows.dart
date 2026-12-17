import 'dart:ffi';
import 'dart:io';

typedef _GetProcessHeapNative = IntPtr Function();
typedef _GetProcessHeapDart = int Function();

typedef _HeapAllocNative = Pointer<Void> Function(
  IntPtr hHeap,
  Uint32 dwFlags,
  IntPtr dwBytes,
);
typedef _HeapAllocDart = Pointer<Void> Function(
  int hHeap,
  int dwFlags,
  int dwBytes,
);

typedef _HeapFreeNative = Int32 Function(
  IntPtr hHeap,
  Uint32 dwFlags,
  Pointer<Void> lpMem,
);
typedef _HeapFreeDart = int Function(
  int hHeap,
  int dwFlags,
  Pointer<Void> lpMem,
);

typedef _GetDiskFreeSpaceExWNative = Int32 Function(
  Pointer<Uint16> lpDirectoryName,
  Pointer<Uint64> lpFreeBytesAvailableToCaller,
  Pointer<Uint64> lpTotalNumberOfBytes,
  Pointer<Uint64> lpTotalNumberOfFreeBytes,
);
typedef _GetDiskFreeSpaceExWDart = int Function(
  Pointer<Uint16> lpDirectoryName,
  Pointer<Uint64> lpFreeBytesAvailableToCaller,
  Pointer<Uint64> lpTotalNumberOfBytes,
  Pointer<Uint64> lpTotalNumberOfFreeBytes,
);

/// Fast, locale-independent, zero-subprocess Windows disk free space query
/// via kernel32.dll `GetDiskFreeSpaceExW` (<0.05 ms vs 500-2000 ms for
/// spawning cmd.exe + fsutil/powershell.exe).
class WindowsDiskSpace {
  static DynamicLibrary? _kernel32;
  static _GetProcessHeapDart? _getProcessHeap;
  static _HeapAllocDart? _heapAlloc;
  static _HeapFreeDart? _heapFree;
  static _GetDiskFreeSpaceExWDart? _getDiskFreeSpaceExW;
  static bool _initFailed = false;

  static bool _ensureLoaded() {
    if (_getDiskFreeSpaceExW != null) return true;
    if (_initFailed || !Platform.isWindows) return false;
    try {
      final lib = _kernel32 ??= DynamicLibrary.open('kernel32.dll');
      _getProcessHeap = lib
          .lookupFunction<_GetProcessHeapNative, _GetProcessHeapDart>(
            'GetProcessHeap',
          );
      _heapAlloc = lib.lookupFunction<_HeapAllocNative, _HeapAllocDart>(
        'HeapAlloc',
      );
      _heapFree = lib.lookupFunction<_HeapFreeNative, _HeapFreeDart>(
        'HeapFree',
      );
      _getDiskFreeSpaceExW = lib
          .lookupFunction<_GetDiskFreeSpaceExWNative, _GetDiskFreeSpaceExWDart>(
            'GetDiskFreeSpaceExW',
          );
      return true;
    } catch (_) {
      _initFailed = true;
      return false;
    }
  }

  /// Returns free bytes available to the calling user for [directoryPath],
  /// or `null` if unavailable / not on Windows.
  static int? getAvailableBytes(String directoryPath) {
    if (!_ensureLoaded()) return null;
    final heap = _getProcessHeap!();
    if (heap == 0) return null;

    const heapZeroMemory = 0x00000008;
    final units = directoryPath.codeUnits;
    final pathByteLen = (units.length + 1) * 2;

    final pathMem = _heapAlloc!(heap, heapZeroMemory, pathByteLen);
    if (pathMem == nullptr) return null;
    final outMem = _heapAlloc!(heap, heapZeroMemory, 8);
    if (outMem == nullptr) {
      _heapFree!(heap, 0, pathMem);
      return null;
    }

    try {
      final pathPtr = pathMem.cast<Uint16>();
      for (int i = 0; i < units.length; i++) {
        pathPtr[i] = units[i];
      }
      pathPtr[units.length] = 0;

      final freePtr = outMem.cast<Uint64>();
      final ok = _getDiskFreeSpaceExW!(pathPtr, freePtr, nullptr, nullptr);
      if (ok == 0) return null;
      final value = freePtr.value;
      return value >= 0 ? value : null;
    } catch (_) {
      return null;
    } finally {
      _heapFree!(heap, 0, pathMem);
      _heapFree!(heap, 0, outMem);
    }
  }
}
