#include "desktop_shell.h"

#include <dwmapi.h>
#include <shellapi.h>
#include <shobjidl.h>

#include <algorithm>

#include "resource.h"

#define SBOX_WIDEN2(x) L##x
#define SBOX_WIDEN(x) SBOX_WIDEN2(x)

namespace {

constexpr UINT kTrayMessage = WM_APP + 71;
constexpr UINT kTrayId = 1;
constexpr UINT_PTR kExitTimer = 7101;
constexpr UINT kMenuOpen = 1;
constexpr UINT kMenuExit = 2;
constexpr const wchar_t kProduct[] = SBOX_WIDEN(SBOX_PRODUCT_NAME);
constexpr const wchar_t kWindowKey[] = L"Software\\SBOX\\" SBOX_WIDEN(SBOX_PRODUCT_NAME);
constexpr const wchar_t kWindowValue[] = L"Window";
constexpr const wchar_t kRunKey[] = L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";

std::wstring RunCommand() {
  wchar_t path[MAX_PATH * 2] = {};
  ::GetModuleFileNameW(nullptr, path, MAX_PATH * 2 - 1);
  return L"\"" + std::wstring(path) + L"\" " + DesktopShell::kHiddenArg;
}

std::wstring ReadRun() {
  wchar_t buf[2048] = {};
  DWORD size = sizeof(buf);
  return ::RegGetValueW(HKEY_CURRENT_USER, kRunKey, kProduct, RRF_RT_REG_SZ, nullptr, buf, &size) == ERROR_SUCCESS
             ? std::wstring(buf)
             : std::wstring();
}

bool WriteRun(bool on) {
  if (!on) {
    const LSTATUS r = ::RegDeleteKeyValueW(HKEY_CURRENT_USER, kRunKey, kProduct);
    return r == ERROR_SUCCESS || r == ERROR_FILE_NOT_FOUND;
  }
  const std::wstring cmd = RunCommand();
  return ::RegSetKeyValueW(HKEY_CURRENT_USER, kRunKey, kProduct, REG_SZ, cmd.c_str(),
                           static_cast<DWORD>((cmd.size() + 1) * sizeof(wchar_t))) == ERROR_SUCCESS;
}

NOTIFYICONDATAW TrayData(HWND window) {
  NOTIFYICONDATAW d = {};
  d.cbSize = sizeof(d);
  d.hWnd = window;
  d.uID = kTrayId;
  return d;
}

}  // namespace

UINT DesktopShell::ShowMessageId() {
  static const UINT id = ::RegisterWindowMessageW(L"SBOX_APP_SHOW_" SBOX_WIDEN(SBOX_BINARY_NAME));
  return id;
}

UINT DesktopShell::QuitMessageId() {
  static const UINT id = ::RegisterWindowMessageW(L"SBOX_APP_QUIT_" SBOX_WIDEN(SBOX_BINARY_NAME));
  return id;
}

DesktopShell::DesktopShell(HWND window, flutter::BinaryMessenger* messenger, bool start_hidden)
    : window_(window), hidden_(start_hidden), taskbar_created_(::RegisterWindowMessageW(L"TaskbarCreated")) {
  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "com.sboxhrm/desktop", &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    const auto* arg = std::get_if<bool>(call.arguments());
    const std::string& name = call.method_name();
    if (name == "setBackground" && arg != nullptr) {
      SetBackground(*arg);
      result->Success();
    } else if (name == "setAutoStart" && arg != nullptr) {
      result->Success(flutter::EncodableValue(WriteRun(*arg)));
    } else if (name == "getAutoStart") {
      result->Success(flutter::EncodableValue(!ReadRun().empty()));
    } else if (name == "show") {
      if (hidden_) Show();
      result->Success();
    } else if (name == "isHidden") {
      result->Success(flutter::EncodableValue(hidden_));
    } else if (name == "showKeyboard" && arg != nullptr) {
      if (!hidden_) keyboard_->Show(*arg);
      result->Success();
    } else if (name == "hideKeyboard") {
      keyboard_->Hide();
      result->Success();
    } else if (name == "quit") {
      result->Success();
      ::PostMessageW(window_, WM_TIMER, kExitTimer, 0);
    } else {
      result->NotImplemented();
    }
  });
  keyboard_ = std::make_unique<TouchKeyboard>(window_, [this](double inset) {
    channel_->InvokeMethod("keyboardInset", std::make_unique<flutter::EncodableValue>(inset));
  });
  RestorePlacement();
  // App chuyển chỗ (cài lại nơi khác): lệnh tự mở phải trỏ đúng tệp đang chạy.
  const std::wstring run = ReadRun();
  if (!run.empty() && run != RunCommand()) WriteRun(true);
  if (hidden_) {
    BOOL cloak = TRUE;
    ::DwmSetWindowAttribute(window_, DWMWA_CLOAK, &cloak, sizeof(cloak));
    UpdateTray();
  }
}

DesktopShell::~DesktopShell() {
  if (tray_added_) {
    NOTIFYICONDATAW d = TrayData(window_);
    ::Shell_NotifyIconW(NIM_DELETE, &d);
  }
}

void DesktopShell::RestorePlacement() {
  WINDOWPLACEMENT p = {};
  DWORD size = sizeof(p);
  const bool saved = ::RegGetValueW(HKEY_CURRENT_USER, kWindowKey, kWindowValue, RRF_RT_REG_BINARY, nullptr, &p,
                                    &size) == ERROR_SUCCESS &&
                     size == sizeof(p) && p.length == sizeof(p) &&
                     // Màn hình lần trước còn cắm: cửa sổ phải nằm trên một màn đang có.
                     ::MonitorFromRect(&p.rcNormalPosition, MONITOR_DEFAULTTONULL) != nullptr;
  if (saved) {
    pending_maximize_ = p.showCmd == SW_SHOWMAXIMIZED;
    p.showCmd = SW_HIDE;
    ::SetWindowPlacement(window_, &p);
    return;
  }
#ifdef SBOX_VARIANT_POS
  pending_maximize_ = true;
#endif
  // Màn nhỏ (1024x768, 1366x768, hoặc phóng chữ 125–150%): cỡ mặc định lớn hơn màn, nút ở đáy bị khuất.
  MONITORINFO m = {};
  m.cbSize = sizeof(m);
  RECT r;
  if (!::GetWindowRect(window_, &r) ||
      !::GetMonitorInfoW(::MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST), &m)) {
    return;
  }
  const LONG w = std::min(r.right - r.left, m.rcWork.right - m.rcWork.left);
  const LONG h = std::min(r.bottom - r.top, m.rcWork.bottom - m.rcWork.top);
  const LONG x = std::max(m.rcWork.left, std::min(r.left, m.rcWork.right - w));
  const LONG y = std::max(m.rcWork.top, std::min(r.top, m.rcWork.bottom - h));
  ::SetWindowPos(window_, nullptr, x, y, w, h, SWP_NOZORDER | SWP_NOACTIVATE);
}

void DesktopShell::SavePlacement() {
  WINDOWPLACEMENT p = {};
  p.length = sizeof(p);
  if (!::GetWindowPlacement(window_, &p)) return;
  const bool maximized = pending_maximize_ || p.showCmd == SW_SHOWMAXIMIZED ||
                         (p.showCmd == SW_SHOWMINIMIZED && (p.flags & WPF_RESTORETOMAXIMIZED) != 0);
  p.showCmd = maximized ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL;
  p.flags = 0;
  ::RegSetKeyValueW(HKEY_CURRENT_USER, kWindowKey, kWindowValue, REG_BINARY, &p, sizeof(p));
}

void DesktopShell::ShowFirst() {
  ::ShowWindow(window_, pending_maximize_ ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL);
  pending_maximize_ = false;
}

void DesktopShell::OnFirstFrame() {
  if (!hidden_) return;
  ::ShowWindow(window_, SW_SHOWNOACTIVATE);
  SetTaskbarButton(false);
}

void DesktopShell::SetTaskbarButton(bool visible) {
  ITaskbarList* list = nullptr;
  if (FAILED(::CoCreateInstance(CLSID_TaskbarList, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&list)))) return;
  if (SUCCEEDED(list->HrInit())) {
    if (visible) {
      list->AddTab(window_);
    } else {
      list->DeleteTab(window_);
    }
  }
  list->Release();
}

void DesktopShell::Show() {
  hidden_ = false;
  BOOL cloak = FALSE;
  ::DwmSetWindowAttribute(window_, DWMWA_CLOAK, &cloak, sizeof(cloak));
  SetTaskbarButton(true);
  ::ShowWindow(window_, pending_maximize_ ? SW_SHOWMAXIMIZED : ::IsIconic(window_) ? SW_RESTORE : SW_SHOW);
  pending_maximize_ = false;
  ::SetForegroundWindow(window_);
  UpdateTray();
}

void DesktopShell::Hide() {
  keyboard_->Hide();
  SavePlacement();
  // Thu nhỏ rồi mới đóng: khôi phục trước, cửa sổ thu nhỏ thì Flutter ngừng vẽ.
  if (::IsIconic(window_)) {
    WINDOWPLACEMENT p = {};
    p.length = sizeof(p);
    pending_maximize_ = ::GetWindowPlacement(window_, &p) && (p.flags & WPF_RESTORETOMAXIMIZED) != 0;
    ::ShowWindow(window_, SW_SHOWNOACTIVATE);
  }
  hidden_ = true;
  BOOL cloak = TRUE;
  ::DwmSetWindowAttribute(window_, DWMWA_CLOAK, &cloak, sizeof(cloak));
  SetTaskbarButton(false);
  // Trả bàn phím cho màn hình nền — không để cửa sổ đang ẩn nhận phím / máy quét mã.
  if (::GetForegroundWindow() == window_) ::SetForegroundWindow(::GetShellWindow());
  UpdateTray();
  if (!balloon_shown_) {
    balloon_shown_ = true;
    Balloon(std::wstring(kProduct) + L" vẫn đang chạy",
            L"Vẫn nhận lệnh in của máy khác. Muốn tắt hẳn: chuột phải biểu tượng này → Thoát.");
  }
}

void DesktopShell::SetBackground(bool on) {
  background_ = on;
  // Đang nhận lệnh in thì máy không tự ngủ (màn hình vẫn tắt được): máy ngủ là máy khác gửi in không ra.
  ::SetThreadExecutionState(on ? (ES_CONTINUOUS | ES_SYSTEM_REQUIRED) : ES_CONTINUOUS);
  UpdateTray();
}

void DesktopShell::UpdateTray() {
  // Đang ẩn thì luôn giữ biểu tượng, không thì người dùng hết đường mở lại cửa sổ.
  const bool want = background_ || hidden_;
  NOTIFYICONDATAW d = TrayData(window_);
  if (!want) {
    if (tray_added_) ::Shell_NotifyIconW(NIM_DELETE, &d);
    tray_added_ = false;
    return;
  }
  d.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  d.uCallbackMessage = kTrayMessage;
  d.hIcon = static_cast<HICON>(::LoadImageW(::GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
                                            ::GetSystemMetrics(SM_CXSMICON), ::GetSystemMetrics(SM_CYSMICON),
                                            LR_SHARED));
  const std::wstring tip = std::wstring(kProduct) + (background_ ? L" · đang nhận lệnh in" : L"");
  ::wcsncpy_s(d.szTip, tip.c_str(), _TRUNCATE);
  if (tray_added_ && ::Shell_NotifyIconW(NIM_MODIFY, &d)) return;
  tray_added_ = ::Shell_NotifyIconW(NIM_ADD, &d) != FALSE;
}

void DesktopShell::Balloon(const std::wstring& title, const std::wstring& text) {
  if (!tray_added_) return;
  NOTIFYICONDATAW d = TrayData(window_);
  d.uFlags = NIF_INFO;
  d.dwInfoFlags = NIIF_INFO;
  ::wcsncpy_s(d.szInfoTitle, title.c_str(), _TRUNCATE);
  ::wcsncpy_s(d.szInfo, text.c_str(), _TRUNCATE);
  ::Shell_NotifyIconW(NIM_MODIFY, &d);
}

void DesktopShell::ShowMenu() {
  HMENU menu = ::CreatePopupMenu();
  ::AppendMenuW(menu, MF_STRING, kMenuOpen, (std::wstring(L"Mở ") + kProduct).c_str());
  ::AppendMenuW(menu, MF_STRING, kMenuExit, background_ ? L"Thoát (ngừng nhận lệnh in)" : L"Thoát");
  ::SetMenuDefaultItem(menu, kMenuOpen, FALSE);
  POINT p;
  ::GetCursorPos(&p);
  // Bắt buộc với menu khay: không đưa lên trước thì bấm ra ngoài menu không đóng.
  ::SetForegroundWindow(window_);
  const UINT cmd = ::TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON, p.x, p.y, 0, window_, nullptr);
  ::DestroyMenu(menu);
  if (cmd == kMenuOpen) {
    Show();
  } else if (cmd == kMenuExit) {
    RequestExit();
  } else if (hidden_) {
    ::SetForegroundWindow(::GetShellWindow());
  }
}

void DesktopShell::RequestExit() {
  // App báo máy chủ «ngừng nhận lệnh in» rồi gọi lại «quit»; quá 5 giây (mất mạng) thì thoát luôn.
  channel_->InvokeMethod("exit", nullptr);
  ::SetTimer(window_, kExitTimer, 5000, nullptr);
}

bool DesktopShell::HandleMessage(UINT message, WPARAM wparam, LPARAM lparam, LRESULT* result) {
  *result = 0;
  if (message == taskbar_created_) {
    // Explorer khởi động lại: biểu tượng khay mất, phải thêm lại.
    tray_added_ = false;
    UpdateTray();
    if (hidden_) SetTaskbarButton(false);
    return false;
  }
  if (message == ShowMessageId()) {
    Show();
    return true;
  }
  if (message == QuitMessageId()) {
    RequestExit();
    return true;
  }
  switch (message) {
    case WM_GETMINMAXINFO: {
      // Nhỏ hơn cỡ này thì màn bán hàng vỡ bố cục; không vượt quá màn đang dùng.
      auto* info = reinterpret_cast<MINMAXINFO*>(lparam);
      const UINT dpi = ::GetDpiForWindow(window_);
      MONITORINFO m = {};
      m.cbSize = sizeof(m);
      ::GetMonitorInfoW(::MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST), &m);
      info->ptMinTrackSize.x = std::min<LONG>(::MulDiv(1000, dpi, 96), m.rcWork.right - m.rcWork.left);
      info->ptMinTrackSize.y = std::min<LONG>(::MulDiv(560, dpi, 96), m.rcWork.bottom - m.rcWork.top);
      return true;
    }
    case WM_ENDSESSION:
      if (wparam && !hidden_) SavePlacement();
      return false;
    case WM_CLOSE:
      if (!background_) {
        SavePlacement();
        return false;
      }
      Hide();
      return true;
    case WM_TIMER:
      if (keyboard_ && keyboard_->OnTimer(wparam)) return true;
      if (wparam != kExitTimer) return false;
      ::KillTimer(window_, kExitTimer);
      if (!hidden_) SavePlacement();
      ::DestroyWindow(window_);
      return true;
    case kTrayMessage:
      if (lparam == WM_LBUTTONUP || lparam == WM_LBUTTONDBLCLK || lparam == NIN_BALLOONUSERCLICK) {
        Show();
      } else if (lparam == WM_RBUTTONUP) {
        ShowMenu();
      }
      return true;
  }
  return false;
}
