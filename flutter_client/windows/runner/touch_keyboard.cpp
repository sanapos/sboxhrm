#include "touch_keyboard.h"

#include <inputpaneinterop.h>
#include <inputscope.h>
#include <roapi.h>
#include <shellapi.h>
#include <windows.ui.viewmanagement.h>
#include <wrl/implements.h>
#include <wrl/wrappers/corewrappers.h>

#include <algorithm>
#include <utility>

namespace {

using Microsoft::WRL::ClassicCom;
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::RuntimeClass;
using Microsoft::WRL::RuntimeClassFlags;
using Microsoft::WRL::Wrappers::HStringReference;

// Giao diện của TabTip.exe (chương trình bàn phím cảm ứng) — không có trong Windows SDK.
struct __declspec(uuid("37c994e7-432b-4834-a2f7-dce1f13b834b")) ITipInvocation : IUnknown {
  virtual HRESULT STDMETHODCALLTYPE Toggle(HWND window) = 0;
};
constexpr UINT_PTR kKeyboardTimer = 7102;
constexpr CLSID kUiHostNoLaunch = {0x4ce576fa, 0x83dc, 0x4f88, {0x95, 0x1c, 0x9d, 0x07, 0x82, 0xb4, 0xe3, 0x76}};

class PaneHandler : public RuntimeClass<RuntimeClassFlags<ClassicCom>, IFrameworkInputPaneHandler> {
 public:
  explicit PaneHandler(std::function<void(const RECT*)> on_rect) : on_rect_(std::move(on_rect)) {}

  IFACEMETHODIMP Showing(RECT* rect, BOOL) override {
    on_rect_(rect);
    return S_OK;
  }
  IFACEMETHODIMP Hiding(BOOL) override {
    on_rect_(nullptr);
    return S_OK;
  }

 private:
  std::function<void(const RECT*)> on_rect_;
};

}  // namespace

TouchKeyboard::TouchKeyboard(HWND window, std::function<void(double)> on_inset)
    : window_(window), on_inset_(std::move(on_inset)) {
  if (FAILED(::CoCreateInstance(CLSID_FrameworkInputPane, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&pane_)))) return;
  auto handler = Microsoft::WRL::Make<PaneHandler>([this](const RECT* r) { OnRect(r); });
  if (!handler || FAILED(pane_->AdviseWithHWND(window_, handler.Get(), &cookie_))) pane_.Reset();
}

TouchKeyboard::~TouchKeyboard() {
  if (pane_) pane_->Unadvise(cookie_);
}

void TouchKeyboard::OnRect(const RECT* screen_rect) {
  double inset = 0;
  if (screen_rect != nullptr) {
    RECT client;
    ::GetClientRect(window_, &client);
    ::MapWindowPoints(window_, nullptr, reinterpret_cast<POINT*>(&client), 2);
    RECT cover;
    // Gắn đáy, hoặc nổi ngay sát đáy (kiểu mặc định của Windows 11). Bàn phím nhỏ / đã kéo lên cao thì không đẩy app.
    if (::IntersectRect(&cover, &client, screen_rect) &&
        (cover.right - cover.left) * 3 > client.right - client.left && screen_rect->bottom >= client.bottom - 80) {
      inset = (client.bottom - cover.top) * 96.0 / ::GetDpiForWindow(window_);
    }
  }
  if (screen_rect == nullptr) wanted_ = busy_ && wanted_;
  on_inset_(inset);
}

void TouchKeyboard::Pane(bool show) {
  ComPtr<IInputPaneInterop> interop;
  if (FAILED(::RoGetActivationFactory(HStringReference(RuntimeClass_Windows_UI_ViewManagement_InputPane).Get(),
                                      IID_PPV_ARGS(&interop)))) {
    return;
  }
  ComPtr<ABI::Windows::UI::ViewManagement::IInputPane2> pane;
  if (FAILED(interop->GetForWindow(window_, IID_PPV_ARGS(&pane)))) return;
  boolean done = false;
  if (show) {
    pane->TryShow(&done);
  } else {
    pane->TryHide(&done);
  }
}

bool TouchKeyboard::Visible() {
  RECT r = {};
  return pane_ && SUCCEEDED(pane_->Location(&r)) && !::IsRectEmpty(&r);
}

void TouchKeyboard::Toggle() {
  ComPtr<ITipInvocation> tip;
  if (SUCCEEDED(::CoCreateInstance(kUiHostNoLaunch, nullptr, CLSCTX_INPROC_HANDLER | CLSCTX_LOCAL_SERVER,
                                   IID_PPV_ARGS(&tip)))) {
    tip->Toggle(::GetDesktopWindow());
  } else if (wanted_) {
    // TabTip chưa chạy: mở nó lên, lần đầu nó tự hiện bàn phím.
    wchar_t path[MAX_PATH] = {};
    ::ExpandEnvironmentStringsW(L"%CommonProgramFiles%\\Microsoft Shared\\ink\\TabTip.exe", path, MAX_PATH);
    ::ShellExecuteW(nullptr, nullptr, path, nullptr, nullptr, SW_SHOWNORMAL);
  }
}

void TouchKeyboard::Show(bool numeric) {
  // Bàn phím đọc kiểu nhập từ cửa sổ đang giữ focus (khung vẽ của Flutter, không phải cửa sổ ngoài).
  // Windows SDK không kèm msctf.lib nên gọi qua GetProcAddress.
  using SetScope = HRESULT(WINAPI*)(HWND, InputScope);
  static const auto set_scope =
      reinterpret_cast<SetScope>(::GetProcAddress(::LoadLibraryW(L"msctf.dll"), "SetInputScope"));
  HWND focus = ::GetFocus();
  if (focus != nullptr && set_scope != nullptr) set_scope(focus, numeric ? IS_NUMBER : IS_DEFAULT);
  Want(true);
}

void TouchKeyboard::Hide() {
  if (wanted_ || busy_) Want(false);
}

// App gọi hiện / ẩn dồn dập (đổi ô, đóng hộp thoại), mà lệnh của TabTip chỉ có «đảo trạng thái» và mất chừng 0,1 giây
// mới có tác dụng → gọi hai lần liền là bật rồi tắt. Nên chỉ ghi ý muốn, một nhịp hẹn giờ so với trạng thái thật.
void TouchKeyboard::Want(bool shown) {
  wanted_ = shown;
  tries_ = 0;
  if (!pane_ || busy_) return;
  busy_ = true;
  ::SetTimer(window_, kKeyboardTimer, 60, nullptr);
}

bool TouchKeyboard::OnTimer(WPARAM id) {
  if (id != kKeyboardTimer) return false;
  ::KillTimer(window_, kKeyboardTimer);
  busy_ = false;
  if (Visible() == wanted_ || tries_ >= 3) return true;
  // TryShow / TryHide là cách chính thức nhưng có máy (Windows 11 không màn cảm ứng) báo thành công mà bàn phím
  // không hiện; TabTip thì chạy → thử TabTip trước, chưa được mới tới cách kia.
  if (tries_++ == 1) {
    Pane(wanted_);
  } else {
    Toggle();
  }
  busy_ = true;
  ::SetTimer(window_, kKeyboardTimer, 700, nullptr);
  return true;
}
