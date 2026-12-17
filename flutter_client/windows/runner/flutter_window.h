#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>
#include <shellapi.h>

#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> window_channel_;
  bool first_frame_rendered_ = false;
  bool startup_dark_ = false;
  std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> first_frame_result_;
  NOTIFYICONDATAW tray_icon_{};
  bool tray_registered_ = false;
  bool english_ = false;
  int resize_direction_ = 0;
  RECT resize_bounds_{};
  POINT resize_origin_{};
  UINT taskbar_created_ = RegisterWindowMessageW(L"TaskbarCreated");
  void RegisterTrayIcon();
  void DispatchTrayAction(HWND hwnd, const char* action);
  void HandleTrayActionFallback(HWND hwnd, const char* action);
  void QuitInterface();
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
