#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "desktop_shell.h"
#include "flutter_window.h"
#include "utils.h"

#define SBOX_WIDEN2(x) L##x
#define SBOX_WIDEN(x) SBOX_WIDEN2(x)

namespace {

constexpr const wchar_t kAppTitle[] = SBOX_WIDEN(SBOX_PRODUCT_NAME);

// Đưa cửa sổ đang chạy lên trước. Cửa sổ có thể chưa kịp tạo (bấm đúp biểu tượng) nên chờ tối đa 5 giây.
void ActivateRunningWindow() {
  for (int i = 0; i < 50; ++i) {
    HWND existing = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", kAppTitle);
    if (existing != nullptr) {
      // Cửa sổ có thể đang ẩn dưới khay: nhờ chính app đó tự hiện.
      DWORD pid = 0;
      ::GetWindowThreadProcessId(existing, &pid);
      ::AllowSetForegroundWindow(pid);
      ::PostMessageW(existing, DesktopShell::ShowMessageId(), 0, 0);
      return;
    }
    ::Sleep(100);
  }
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  const bool start_hidden = command_line != nullptr && ::wcsstr(command_line, DesktopShell::kHiddenArg) != nullptr;
  // Chỉ chạy một cửa sổ mỗi bản: hai app dùng chung tệp thiết lập và kho đơn offline sẽ ghi đè lên nhau.
  // Windows tự nhả mutex khi tiến trình kết thúc, kể cả khi dừng đột ngột.
  HANDLE single_instance = ::CreateMutexW(
      nullptr, FALSE, L"Local\\SBOX_APP_" SBOX_WIDEN(SBOX_BINARY_NAME));
  if (single_instance != nullptr && ::GetLastError() == ERROR_ALREADY_EXISTS) {
    if (!start_hidden) {
      ActivateRunningWindow();
    }
    ::CloseHandle(single_instance);
    return EXIT_SUCCESS;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project, start_hidden);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1366, 800);
  if (!window.Create(kAppTitle, origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  if (single_instance != nullptr) {
    ::CloseHandle(single_instance);
  }
  return EXIT_SUCCESS;
}
