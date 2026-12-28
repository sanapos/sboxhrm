#ifndef RUNNER_DESKTOP_SHELL_H_
#define RUNNER_DESKTOP_SHELL_H_

#include <flutter/binary_messenger.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <memory>
#include <string>

#include "touch_keyboard.h"

// Chạy ngầm để nhận lệnh in của máy khác: đóng cửa sổ thì thu xuống khay cạnh đồng hồ, tự mở cùng Windows.
//
// Cửa sổ không bị SW_HIDE mà «che» bằng DWM (DWMWA_CLOAK): Flutter ngừng vẽ khi cửa sổ bị ẩn / thu nhỏ, app mở ẩn lúc
// bật máy sẽ không dựng được màn chính nên không bao giờ nhận lệnh in.
class DesktopShell {
 public:
  // Tham số dòng lệnh: mở app ẩn dưới khay (khởi động cùng Windows).
  static constexpr const wchar_t kHiddenArg[] = L"--nen";

  DesktopShell(HWND window, flutter::BinaryMessenger* messenger, bool start_hidden);
  ~DesktopShell();

  // true = đã xử lý, không chuyển tiếp.
  bool HandleMessage(UINT message, WPARAM wparam, LPARAM lparam, LRESULT* result);

  // Khung hình đầu tiên đã sẵn sàng.
  void OnFirstFrame();

  // Hiện cửa sổ lần đầu: đúng chỗ, đúng cỡ lần trước; máy mới thì mở lớn hết màn.
  void ShowFirst();

  static UINT ShowMessageId();
  static UINT QuitMessageId();

 private:
  void Show();
  void Hide();
  void SetBackground(bool on);
  void RequestExit();
  void UpdateTray();
  void Balloon(const std::wstring& title, const std::wstring& text);
  void ShowMenu();
  void SetTaskbarButton(bool visible);
  void RestorePlacement();
  void SavePlacement();

  HWND window_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  bool background_ = false;
  bool hidden_;
  bool tray_added_ = false;
  bool balloon_shown_ = false;
  // Còn nợ lệnh phóng lớn: cửa sổ mở ẩn chưa được phóng lớn cho tới khi người dùng mở nó.
  bool pending_maximize_ = false;
  std::unique_ptr<TouchKeyboard> keyboard_;
  UINT taskbar_created_;
};

#endif  // RUNNER_DESKTOP_SHELL_H_
