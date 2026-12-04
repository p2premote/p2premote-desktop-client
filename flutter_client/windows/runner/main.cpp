#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter_windows.h>
#include <windows.h>
#include <algorithm>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  auto command_line_arguments = GetCommandLineArguments();
  HWND existing = FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"p2pRemote");
  if (std::find(command_line_arguments.begin(), command_line_arguments.end(),
                "--quit") != command_line_arguments.end()) {
    if (existing) SendMessageW(existing, WM_APP + 2, 0, 0);
    return EXIT_SUCCESS;
  }
  if (existing) {
    ShowWindow(existing, IsIconic(existing) ? SW_RESTORE : SW_SHOW);
    SetForegroundWindow(existing);
    return EXIT_SUCCESS;
  }
  HANDLE instance_mutex = CreateMutexW(nullptr, TRUE, L"Local\\p2pRemoteFlutterClient");
  if (!instance_mutex) return EXIT_FAILURE;
  if (GetLastError() == ERROR_ALREADY_EXISTS) {
    CloseHandle(instance_mutex);
    for (int attempt = 0; attempt < 200; ++attempt) {
      existing = FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"p2pRemote");
      if (existing) {
        PostMessageW(existing, WM_APP + 3, 0, 0);
        return EXIT_SUCCESS;
      }
      Sleep(50);
    }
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

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1000, 700);
  RECT work_area;
  if (SystemParametersInfoW(SPI_GETWORKAREA, 0, &work_area, 0)) {
    const HMONITOR monitor = MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY);
    const double scale = FlutterDesktopGetDpiForMonitor(monitor) / 96.0;
    size.width = std::min(size.width,
        static_cast<unsigned int>((work_area.right - work_area.left) / scale) - 32);
    size.height = std::min(size.height,
        static_cast<unsigned int>((work_area.bottom - work_area.top) / scale) - 32);
    origin = Win32Window::Point(
        static_cast<unsigned int>(work_area.left / scale) +
            (static_cast<unsigned int>((work_area.right - work_area.left) / scale) - size.width) / 2,
        static_cast<unsigned int>(work_area.top / scale) +
            (static_cast<unsigned int>((work_area.bottom - work_area.top) / scale) - size.height) / 2);
  }
  if (!window.Create(L"p2pRemote", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  ReleaseMutex(instance_mutex);
  CloseHandle(instance_mutex);
  return EXIT_SUCCESS;
}
