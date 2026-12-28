#ifndef RUNNER_TOUCH_KEYBOARD_H_
#define RUNNER_TOUCH_KEYBOARD_H_

#include <windows.h>

#include <shobjidl.h>
#include <wrl/client.h>

#include <functional>

// Bàn phím cảm ứng của Windows cho máy tính không có bàn phím rời.
//
// Flutter trên Windows không tự gọi bàn phím này khi chạm ô chữ và cũng không biết nó đang che bao nhiêu màn hình.
class TouchKeyboard {
 public:
  // on_inset: chiều cao (px logic) phần đáy cửa sổ đang bị bàn phím che, 0 khi bàn phím thu lại.
  TouchKeyboard(HWND window, std::function<void(double)> on_inset);
  ~TouchKeyboard();

  TouchKeyboard(const TouchKeyboard&) = delete;
  TouchKeyboard& operator=(const TouchKeyboard&) = delete;

  // numeric: xin bàn phím số (Windows chọn kiểu theo ô đang focus).
  void Show(bool numeric);
  void Hide();

  // Cửa sổ chuyển WM_TIMER vào đây. true = đã xử lý.
  bool OnTimer(WPARAM id);

 private:
  void Want(bool shown);
  void Pane(bool show);
  bool Visible();
  void Toggle();
  void OnRect(const RECT* screen_rect);

  HWND window_;
  std::function<void(double)> on_inset_;
  Microsoft::WRL::ComPtr<IFrameworkInputPane> pane_;
  DWORD cookie_ = 0;
  bool wanted_ = false;
  bool busy_ = false;
  int tries_ = 0;
};

#endif  // RUNNER_TOUCH_KEYBOARD_H_
