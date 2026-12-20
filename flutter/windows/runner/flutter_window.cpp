#include "flutter_window.h"

#include <flutter_windows.h>

#include <optional>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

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

  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "camboard/window",
          &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "restore") {
          RestoreFromCompact();
          result->Success();
        } else if (call.method_name() == "compact") {
          EnterCompactMode();
          result->Success();
        } else {
          result->NotImplemented();
        }
      });

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  window_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::EnterCompactMode() {
  if (compact_) {
    return;
  }

  HWND hwnd = GetHandle();
  if (!hwnd) {
    return;
  }

  saved_placement_.length = sizeof(WINDOWPLACEMENT);
  if (!GetWindowPlacement(hwnd, &saved_placement_)) {
    saved_placement_ = {};
    return;
  }

  HMONITOR monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
  MONITORINFO monitor_info = {};
  monitor_info.cbSize = sizeof(MONITORINFO);
  if (!GetMonitorInfo(monitor, &monitor_info)) {
    saved_placement_ = {};
    return;
  }

  UINT dpi = FlutterDesktopGetDpiForMonitor(
      MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST));
  if (dpi == 0) {
    dpi = 96;
  }

  const int width = MulDiv(144, dpi, 96);
  int height = MulDiv(640, dpi, 96);
  const int work_height =
      monitor_info.rcWork.bottom - monitor_info.rcWork.top;
  const int margin = MulDiv(12, dpi, 96);
  if (height > work_height - margin * 2) {
    height = work_height - margin * 2;
  }
  const int x = monitor_info.rcWork.left + margin;
  const int y = monitor_info.rcWork.top +
                (work_height - height) / 2;

  compact_ = true;
  SetWindowPos(hwnd, HWND_TOPMOST, x, y, width, height,
               SWP_SHOWWINDOW | SWP_FRAMECHANGED);
  ShowWindow(hwnd, SW_SHOWNORMAL);
  SetForegroundWindow(hwnd);
}

void FlutterWindow::RestoreFromCompact() {
  if (!compact_) {
    return;
  }

  HWND hwnd = GetHandle();
  if (!hwnd) {
    return;
  }

  compact_ = false;
  SetWindowPos(hwnd, HWND_NOTOPMOST, 0, 0, 0, 0,
               SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_FRAMECHANGED);
  if (saved_placement_.length != 0) {
    SetWindowPlacement(hwnd, &saved_placement_);
    const int show_command =
        saved_placement_.showCmd == SW_SHOWMINIMIZED
            ? SW_RESTORE
            : saved_placement_.showCmd;
    ShowWindow(hwnd, show_command);
  } else {
    ShowWindow(hwnd, SW_RESTORE);
  }
  saved_placement_ = {};
  SetForegroundWindow(hwnd);
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == WM_SYSCOMMAND) {
    const WPARAM command = wparam & 0xFFF0;
    if (command == SC_MINIMIZE) {
      EnterCompactMode();
      return 0;
    }
    if (compact_ && (command == SC_RESTORE || command == SC_MAXIMIZE)) {
      RestoreFromCompact();
      return 0;
    }
  }

  if (message == WM_SIZE && wparam == SIZE_MINIMIZED && !compact_) {
    EnterCompactMode();
    return 0;
  }

  if (message == WM_GETMINMAXINFO && compact_) {
    UINT dpi = FlutterDesktopGetDpiForMonitor(
        MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST));
    if (dpi == 0) {
      dpi = 96;
    }
    auto* info = reinterpret_cast<MINMAXINFO*>(lparam);
    info->ptMinTrackSize.x = MulDiv(104, dpi, 96);
    info->ptMinTrackSize.y = MulDiv(420, dpi, 96);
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
