import 'dart:ffi';
import 'dart:io' show Platform, exit;

/// Ends the process now. On Windows this is TerminateProcess: unlike
/// ExitProcess it skips DLL_PROCESS_DETACH, so a plugin thread holding a lock
/// cannot stall the exit.
Never terminateProcessNow() {
  if (Platform.isWindows) {
    try {
      final kernel32 = DynamicLibrary.open('kernel32.dll');
      final getCurrentProcess = kernel32.lookupFunction<IntPtr Function(),
          int Function()>('GetCurrentProcess');
      final terminateProcess = kernel32.lookupFunction<
          Int32 Function(IntPtr, Uint32),
          int Function(int, int)>('TerminateProcess');
      terminateProcess(getCurrentProcess(), 0);
    } catch (_) {/* fall back to exit(0) */}
  }
  exit(0);
}
