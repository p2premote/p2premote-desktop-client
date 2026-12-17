#include "flutter_window.h"

#include <optional>
#include <algorithm>
#include <cmath>
#include <flutter_windows.h>
#include <dwmapi.h>
#include <commdlg.h>
#include <flutter/standard_method_codec.h>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {
constexpr UINT kTrayMessage = WM_APP + 1;
void ShowClient(HWND window) {
  ShowWindow(window, IsIconic(window) ? SW_RESTORE : SW_SHOW);
  SetForegroundWindow(window);
}
}

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();
  wchar_t theme[16] = L"system";
  DWORD theme_size = sizeof(theme), light = 1, light_size = sizeof(light);
  RegGetValueW(HKEY_CURRENT_USER, L"Software\\p2pRemote\\Flutter", L"Theme",
      RRF_RT_REG_SZ, nullptr, theme, &theme_size);
  RegGetValueW(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
      L"AppsUseLightTheme", RRF_RT_REG_DWORD, nullptr, &light, &light_size);
  startup_dark_ = wcscmp(theme, L"dark") == 0 ||
      (wcscmp(theme, L"system") == 0 && light == 0);
  const MARGINS shadow{1, 1, 1, 1};
  DwmExtendFrameIntoClientArea(GetHandle(), &shadow);
  Show();
  UpdateWindow(GetHandle());

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  ShowWindow(flutter_controller_->view()->GetNativeWindow(), SW_HIDE);
  SetWindowPos(GetHandle(), nullptr, 0, 0, 0, 0,
      SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    first_frame_rendered_ = true;
    ShowWindow(flutter_controller_->view()->GetNativeWindow(), SW_SHOW);
    if (first_frame_result_) {
      first_frame_result_->Success();
      first_frame_result_.reset();
    }
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();
  RegisterTrayIcon();
  window_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "top.p2premote/window",
      &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    const auto& method = call.method_name();
    if (method == "WaitForFirstFrame") {
      if (first_frame_rendered_) result->Success();
      else first_frame_result_ = std::move(result);
      return;
    }
    if (method == "BeginResize") {
      if (!IsZoomed(GetHandle())) {
        const auto& values = std::get<flutter::EncodableMap>(*call.arguments());
        resize_direction_ = std::get<int32_t>(values.at(flutter::EncodableValue("direction")));
        GetWindowRect(GetHandle(), &resize_bounds_);
        const double scale = FlutterDesktopGetDpiForMonitor(
            MonitorFromWindow(GetHandle(), MONITOR_DEFAULTTONEAREST)) / 96.0;
        resize_origin_ = {
          resize_bounds_.left + static_cast<LONG>(std::lround(std::get<double>(values.at(flutter::EncodableValue("x"))) * scale)),
          resize_bounds_.top + static_cast<LONG>(std::lround(std::get<double>(values.at(flutter::EncodableValue("y"))) * scale))};
      }
      result->Success();
      return;
    }
    if (method == "UpdateResize") {
      if (resize_direction_ != 0) {
        POINT pointer; GetCursorPos(&pointer);
        const LONG dx = pointer.x - resize_origin_.x, dy = pointer.y - resize_origin_.y;
        RECT bounds = resize_bounds_;
        const UINT dpi = FlutterDesktopGetDpiForMonitor(
            MonitorFromWindow(GetHandle(), MONITOR_DEFAULTTONEAREST));
        const LONG width = MulDiv(960, dpi, 96), height = MulDiv(600, dpi, 96);
        if (resize_direction_ == WMSZ_LEFT || resize_direction_ == WMSZ_TOPLEFT || resize_direction_ == WMSZ_BOTTOMLEFT)
          bounds.left = (std::min)(bounds.right - width, bounds.left + dx);
        if (resize_direction_ == WMSZ_RIGHT || resize_direction_ == WMSZ_TOPRIGHT || resize_direction_ == WMSZ_BOTTOMRIGHT)
          bounds.right = (std::max)(bounds.left + width, bounds.right + dx);
        if (resize_direction_ == WMSZ_TOP || resize_direction_ == WMSZ_TOPLEFT || resize_direction_ == WMSZ_TOPRIGHT)
          bounds.top = (std::min)(bounds.bottom - height, bounds.top + dy);
        if (resize_direction_ == WMSZ_BOTTOM || resize_direction_ == WMSZ_BOTTOMLEFT || resize_direction_ == WMSZ_BOTTOMRIGHT)
          bounds.bottom = (std::max)(bounds.top + height, bounds.bottom + dy);
        SetWindowPos(GetHandle(), nullptr, bounds.left, bounds.top,
            bounds.right - bounds.left, bounds.bottom - bounds.top,
            SWP_NOZORDER | SWP_NOACTIVATE);
      }
      result->Success();
      return;
    }
    if (method == "EndResize") {
      resize_direction_ = 0;
      result->Success();
      return;
    }
    if (method == "SetWindowLocale") {
      const auto* locale = call.arguments() ? std::get_if<std::string>(call.arguments()) : nullptr;
      english_ = locale && locale->rfind("en", 0) == 0;
      result->Success();
      return;
    }
    if (method == "PickLogExportPath") {
      wchar_t path[MAX_PATH] = L"p2premote-logs.zip";
      OPENFILENAMEW dialog{};
      dialog.lStructSize = sizeof(dialog);
      dialog.hwndOwner = GetHandle();
      dialog.lpstrFilter = L"ZIP archive (*.zip)\0*.zip\0\0";
      dialog.lpstrFile = path;
      dialog.nMaxFile = ARRAYSIZE(path);
      dialog.lpstrDefExt = L"zip";
      dialog.Flags = OFN_OVERWRITEPROMPT | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR;
      if (GetSaveFileNameW(&dialog)) {
        int length = WideCharToMultiByte(CP_UTF8, 0, path, -1, nullptr, 0, nullptr, nullptr);
        std::string selected(length, '\0');
        WideCharToMultiByte(CP_UTF8, 0, path, -1, selected.data(), length, nullptr, nullptr);
        selected.resize(length - 1);
        result->Success(flutter::EncodableValue(selected));
      } else if (CommDlgExtendedError() == 0) result->Success();
      else result->Error("SAVE_DIALOG_FAILED", "Cannot choose export destination");
      return;
    }
    if (method == "GetVersion") { result->Success(flutter::EncodableValue(FLUTTER_VERSION)); return; }
    if (method == "GetUiPreferences") {
      wchar_t theme[16] = L"system";
      DWORD size = sizeof(theme), collapsed = 0, collapsed_size = sizeof(collapsed);
      const wchar_t* key = L"Software\\p2pRemote\\Flutter";
      RegGetValueW(HKEY_CURRENT_USER, key, L"Theme", RRF_RT_REG_SZ, nullptr, theme, &size);
      RegGetValueW(HKEY_CURRENT_USER, key, L"SidebarCollapsed", RRF_RT_REG_DWORD, nullptr, &collapsed, &collapsed_size);
      std::wstring selected(theme);
      result->Success(flutter::EncodableValue(flutter::EncodableMap{
        {flutter::EncodableValue("theme"), flutter::EncodableValue(selected == L"dark" ? "dark" : selected == L"light" ? "light" : "system")},
        {flutter::EncodableValue("collapsed"), flutter::EncodableValue(collapsed != 0)}}));
      return;
    }
    if (method == "SetUiPreferences") {
      const auto* values = call.arguments() ? std::get_if<flutter::EncodableMap>(call.arguments()) : nullptr;
      if (!values) { result->Error("INVALID_ARGUMENT", "UI preferences are required"); return; }
      const auto& theme = std::get<std::string>(values->at(flutter::EncodableValue("theme")));
      std::wstring selected(theme.begin(), theme.end());
      DWORD collapsed = std::get<bool>(values->at(flutter::EncodableValue("collapsed"))) ? 1 : 0;
      HKEY key;
      LSTATUS status = RegCreateKeyExW(HKEY_CURRENT_USER, L"Software\\p2pRemote\\Flutter", 0, nullptr, 0, KEY_SET_VALUE, nullptr, &key, nullptr);
      if (status == ERROR_SUCCESS) {
        status = RegSetValueExW(key, L"Theme", 0, REG_SZ, reinterpret_cast<const BYTE*>(selected.c_str()), static_cast<DWORD>((selected.size() + 1) * sizeof(wchar_t)));
        if (status == ERROR_SUCCESS) status = RegSetValueExW(key, L"SidebarCollapsed", 0, REG_DWORD, reinterpret_cast<const BYTE*>(&collapsed), sizeof(collapsed));
        RegCloseKey(key);
      }
      if (status == ERROR_SUCCESS) result->Success();
      else result->Error("SAVE_FAILED", "Cannot save UI preferences");
      return;
    }
    if (method == "BeginMove") {
      ReleaseCapture();
      PostMessage(GetHandle(), WM_NCLBUTTONDOWN, HTCAPTION, 0);
      result->Success();
      return;
    }
    if (method == "QuitInterface") {
      result->Success();
      PostMessage(GetHandle(), WM_APP + 2, 0, 0);
      return;
    }
    if (method == "HideWindow") {
      if (tray_registered_) ShowWindow(GetHandle(), SW_HIDE);
      result->Success();
      return;
    }
    if (method == "Minimize" || method == "ToggleMaximize" || method == "Close") {
      if (method == "Close") PostMessage(GetHandle(), WM_CLOSE, 0, 0);
      else ShowWindow(GetHandle(), method == "Minimize" ? SW_MINIMIZE :
          IsZoomed(GetHandle()) ? SW_RESTORE : SW_MAXIMIZE);
      result->Success(flutter::EncodableValue(IsZoomed(GetHandle()) != FALSE));
      return;
    }
    if (method == "OpenExternal") {
      const auto* url = call.arguments() ? std::get_if<std::string>(call.arguments()) : nullptr;
      if (!url || (url->rfind("https://", 0) != 0 && url->rfind("http://", 0) != 0)) {
        result->Error("INVALID_ARGUMENT", "An HTTP or HTTPS address is required");
        return;
      }
      int size = MultiByteToWideChar(CP_UTF8, 0, url->c_str(), -1, nullptr, 0);
      std::wstring target(size, L'\0');
      MultiByteToWideChar(CP_UTF8, 0, url->c_str(), -1, target.data(), size);
      auto opened = reinterpret_cast<INT_PTR>(ShellExecuteW(
          GetHandle(), L"open", target.c_str(), nullptr, nullptr, SW_SHOWNORMAL));
      if (opened <= 32) result->Error("OPEN_FAILED", "Cannot open the browser");
      else result->Success();
      return;
    }
    if (call.method_name() != "NotifyApproval") {
      result->NotImplemented();
      return;
    }
    const auto* text = call.arguments() ? std::get_if<std::string>(call.arguments()) : nullptr;
    if (!text) {
      result->Error("INVALID_ARGUMENT", "Notification text is required");
      return;
    }
    NOTIFYICONDATAW notification = tray_icon_;
    notification.uFlags = NIF_INFO;
    notification.dwInfoFlags = NIIF_INFO;
    wcscpy_s(notification.szInfoTitle, L"p2pRemote");
    int length = MultiByteToWideChar(CP_UTF8, 0, text->c_str(), -1,
        notification.szInfo, ARRAYSIZE(notification.szInfo));
    bool shown = length > 0 && Shell_NotifyIconW(NIM_MODIFY, &notification) != FALSE;
    result->Success(flutter::EncodableValue(shown));
  });

  return true;
}

void FlutterWindow::OnDestroy() {
  // Engine shutdown waits for Dart FFI calls to return. Wake the event reader
  // before destroying the engine; the background service stays independent.
  if (HMODULE bridge = GetModuleHandleW(L"p2premote_flutter.dll")) {
    auto stop = reinterpret_cast<void (*)()>(GetProcAddress(bridge, "p2premote_events_stop"));
    if (stop) stop();
  }
  window_channel_ = nullptr;
  if (tray_registered_) {
    Shell_NotifyIconW(NIM_DELETE, &tray_icon_);
    tray_registered_ = false;
  }
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::QuitInterface() {
  SetPropW(GetHandle(), L"p2pRemote.Closing", reinterpret_cast<HANDLE>(1));
  DestroyWindow(GetHandle());
}

void FlutterWindow::DispatchTrayAction(HWND hwnd, const char* action) {
  if (first_frame_rendered_ && window_channel_) {
    const bool was_hidden = !IsWindowVisible(hwnd);
    ShowClient(hwnd);
    window_channel_->InvokeMethod(
        "TrayAction",
        std::make_unique<flutter::EncodableValue>(flutter::EncodableMap{
            {flutter::EncodableValue("action"),
             flutter::EncodableValue(std::string(action))},
            {flutter::EncodableValue("was_hidden"),
             flutter::EncodableValue(was_hidden)},
        }));
    return;
  }
  HandleTrayActionFallback(hwnd, action);
}

void FlutterWindow::HandleTrayActionFallback(HWND hwnd, const char* action) {
  if (std::string(action) == "logout") {
    ShowClient(hwnd);
    return;
  }
  if (std::string(action) == "close_ui") {
    const int answer = MessageBoxW(
        hwnd,
        english_
            ? L"Are you sure you want to close the client UI? The background service will keep running and remote connections will not be affected."
            : L"确定要关闭客户端界面吗？关闭后后台服务仍会继续运行，远程连接不受影响。",
        english_ ? L"Close UI" : L"关闭 UI",
        MB_YESNO | MB_ICONQUESTION | MB_DEFBUTTON2);
    if (answer == IDYES) {
      QuitInterface();
    }
    return;
  }
  if (std::string(action) == "quit_all") {
    const int answer = MessageBoxW(
        hwnd,
        english_
            ? L"Are you sure you want to completely quit p2pRemote? This will close the UI and stop the background service. All remote connections will be disconnected."
            : L"确定要完全关闭 p2pRemote 吗？这将关闭客户端界面并停止后台服务，所有远程连接都会断开，本机在重新启动前将无法被远程访问。",
        english_ ? L"Quit completely" : L"完全关闭",
        MB_YESNO | MB_ICONWARNING | MB_DEFBUTTON2);
    if (answer != IDYES) {
      return;
    }
    bool shutdown_ok = false;
    HMODULE bridge = GetModuleHandleW(L"p2premote_flutter.dll");
    bool loaded_here = false;
    if (!bridge) {
      bridge = LoadLibraryW(L"p2premote_flutter.dll");
      loaded_here = bridge != nullptr;
    }
    if (bridge) {
      using CommandFn = char* (*)(const char*);
      using FreeFn = void (*)(char*);
      auto command = reinterpret_cast<CommandFn>(
          GetProcAddress(bridge, "p2premote_command"));
      auto release = reinterpret_cast<FreeFn>(
          GetProcAddress(bridge, "p2premote_free"));
      if (command && release) {
        if (char* raw = command("{\"t\":\"ShutdownAll\"}")) {
          std::string response(raw);
          release(raw);
          shutdown_ok = response.find("\"response\"") != std::string::npos &&
                        response.find("\"error\"") == std::string::npos;
        }
      }
      if (loaded_here) {
        FreeLibrary(bridge);
      }
    }
    if (shutdown_ok) {
      QuitInterface();
    } else {
      MessageBoxW(
          hwnd,
          english_
              ? L"Failed to stop the background service. Please try again."
              : L"停止后台服务失败，请重试。",
          english_ ? L"Quit completely" : L"完全关闭",
          MB_OK | MB_ICONERROR);
    }
  }
}

void FlutterWindow::RegisterTrayIcon() {
  tray_icon_.cbSize = sizeof(tray_icon_);
  tray_icon_.hWnd = GetHandle();
  tray_icon_.uID = 1;
  tray_icon_.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP;
  tray_icon_.uCallbackMessage = kTrayMessage;
  tray_icon_.hIcon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  wcscpy_s(tray_icon_.szTip, L"p2pRemote");
  tray_registered_ = Shell_NotifyIconW(NIM_ADD, &tray_icon_) != FALSE;
  if (tray_registered_) {
    tray_icon_.uVersion = NOTIFYICON_VERSION_4;
    Shell_NotifyIconW(NIM_SETVERSION, &tray_icon_);
  }
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == WM_NCCALCSIZE) return 0;
  if (message == WM_NCHITTEST) return HTCLIENT;
  if (message == WM_PAINT && !first_frame_rendered_) {
    PAINTSTRUCT paint;
    HDC dc = BeginPaint(hwnd, &paint);
    RECT area; GetClientRect(hwnd, &area);
    HBRUSH background = CreateSolidBrush(startup_dark_ ? RGB(32, 32, 32) : RGB(243, 243, 243));
    FillRect(dc, &area, background);
    DeleteObject(background);
    const UINT dpi = FlutterDesktopGetDpiForMonitor(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST));
    const auto px = [dpi](int value) { return MulDiv(value, dpi, 96); };
    const int center = (area.right - area.left) / 2;
    const int top = (area.bottom - px(48) - px(240)) / 2 + px(48);
    RECT card{center - px(280), top, center + px(280), top + px(240)};
    HBRUSH surface = CreateSolidBrush(startup_dark_ ? RGB(43, 43, 43) : RGB(252, 252, 252));
    HPEN border = CreatePen(PS_SOLID, 1, startup_dark_ ? RGB(62, 62, 62) : RGB(237, 237, 237));
    auto old_brush = SelectObject(dc, surface);
    auto old_pen = SelectObject(dc, border);
    RoundRect(dc, card.left, card.top, card.right, card.bottom, px(16), px(16));
    SelectObject(dc, old_brush); SelectObject(dc, old_pen);
    DeleteObject(surface); DeleteObject(border);
    HICON icon = static_cast<HICON>(LoadImageW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON, px(42), px(42), LR_DEFAULTCOLOR));
    DrawIconEx(dc, center - px(21), top + px(34), icon, px(42), px(42), 0, nullptr, DI_NORMAL);
    DestroyIcon(icon);
    HFONT font = CreateFontW(-px(24), 0, 0, 0, FW_SEMIBOLD, FALSE, FALSE, FALSE, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, L"Segoe UI");
    auto old_font = SelectObject(dc, font);
    SetBkMode(dc, TRANSPARENT); SetTextColor(dc, startup_dark_ ? RGB(245, 245, 245) : RGB(26, 26, 26));
    RECT title{card.left, top + px(92), card.right, top + px(128)};
    DrawTextW(dc, L"正在准备运行环境", -1, &title, DT_CENTER | DT_SINGLELINE);
    SelectObject(dc, old_font); DeleteObject(font);
    font = CreateFontW(-px(14), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, L"Segoe UI");
    old_font = SelectObject(dc, font);
    SetTextColor(dc, startup_dark_ ? RGB(199, 199, 199) : RGB(91, 91, 91));
    RECT subtitle{card.left, top + px(140), card.right, top + px(164)};
    DrawTextW(dc, L"正在启动客户端...", -1, &subtitle, DT_CENTER | DT_SINGLELINE);
    SelectObject(dc, old_font); DeleteObject(font);
    EndPaint(hwnd, &paint);
    return 0;
  }
  if (message == WM_SYSCOMMAND && (wparam & 0xfff0) == SC_SIZE) {
    return DefWindowProcW(hwnd, message, wparam, lparam);
  }
  if (message == WM_NCLBUTTONDOWN && wparam >= HTLEFT && wparam <= HTBOTTOMRIGHT) {
    return DefWindowProcW(hwnd, message, wparam, lparam);
  }
  if (message == WM_GETMINMAXINFO) {
    auto* info = reinterpret_cast<MINMAXINFO*>(lparam);
    const HMONITOR monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
    MONITORINFO screen{sizeof(MONITORINFO)};
    GetMonitorInfo(monitor, &screen);
    info->ptMaxPosition = {screen.rcWork.left - screen.rcMonitor.left,
                          screen.rcWork.top - screen.rcMonitor.top};
    info->ptMaxSize = {screen.rcWork.right - screen.rcWork.left,
                      screen.rcWork.bottom - screen.rcWork.top};
    const UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
    info->ptMinTrackSize = {MulDiv(960, dpi, 96), MulDiv(600, dpi, 96)};
    return 0;
  }
  if (message == WM_SIZE && window_channel_) {
    window_channel_->InvokeMethod("WindowStateChanged",
        std::make_unique<flutter::EncodableValue>(IsZoomed(hwnd) != FALSE));
  }
  if (message == WM_APP + 2) {
    QuitInterface();
    return 0;
  }
  if (message == WM_APP + 3) {
    ShowClient(hwnd);
    return 0;
  }
  if (message == taskbar_created_) {
    RegisterTrayIcon();
    if (!tray_registered_) ShowClient(hwnd);
    return 0;
  }
  if (message == WM_CLOSE && tray_registered_) {
    ShowWindow(hwnd, SW_HIDE);
    return 0;
  }
  if (message == kTrayMessage) {
    const auto event = LOWORD(lparam);
    if (event == NIN_BALLOONUSERCLICK) {
      ShowClient(hwnd);
      if (window_channel_) window_channel_->InvokeMethod("OpenApprovals", nullptr);
    } else if (event == NIN_SELECT || event == NIN_KEYSELECT) {
      ShowClient(hwnd);
    } else if (event == WM_CONTEXTMENU) {
      HMENU menu = CreatePopupMenu();
      AppendMenuW(menu, MF_STRING, 1, english_ ? L"Sign out" : L"退出登录");
      AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
      AppendMenuW(menu, MF_STRING, 2, english_ ? L"Close UI" : L"关闭 UI");
      AppendMenuW(menu, MF_STRING, 3, english_ ? L"Quit completely" : L"完全关闭");
      POINT point;
      GetCursorPos(&point);
      SetForegroundWindow(hwnd);
      UINT selection = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON,
          point.x, point.y, 0, hwnd, nullptr);
      DestroyMenu(menu);
      PostMessage(hwnd, WM_NULL, 0, 0);
      if (selection == 1) DispatchTrayAction(hwnd, "logout");
      if (selection == 2) DispatchTrayAction(hwnd, "close_ui");
      if (selection == 3) DispatchTrayAction(hwnd, "quit_all");
    }
    return 0;
  }
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
