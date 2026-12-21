#include "flutter_window.h"

#include <flutter_windows.h>

#include <algorithm>
#include <optional>
#include <variant>

#include "flutter/generated_plugin_registrant.h"

namespace {
constexpr UINT kShowToolbarMessage = WM_APP + 1;
}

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
                 result) { HandleWindowCall(call, std::move(result)); });

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
    ShowToolbar();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  toolbar_.reset();
  window_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::CreateToolbar() {
  if (toolbar_) {
    return;
  }

  toolbar_ = std::make_unique<ToolbarWindow>(
      [this](const std::string& method,
             const flutter::EncodableMap& arguments) {
        HandleToolbarCall(method, arguments);
      });

  if (!toolbar_->Create(L"CamBoard Toolbar", Point(0, 0), Size(96, 640))) {
    toolbar_.reset();
    return;
  }

  PositionToolbar();
  if (toolbar_state_) {
    toolbar_->SetState(*toolbar_state_);
  }
}

void FlutterWindow::ShowToolbar() {
  CreateToolbar();
  if (!toolbar_) {
    // Never leave the app minimized with no way to restore it if the toolbar
    // engine could not be created.
    RestoreMainWindow();
    return;
  }
  PositionToolbar();
  toolbar_->Show();
}

void FlutterWindow::HideToolbar() {
  if (toolbar_ && toolbar_->GetHandle()) {
    ShowWindow(toolbar_->GetHandle(), SW_HIDE);
  }
}

void FlutterWindow::PositionToolbar() {
  if (!toolbar_ || !toolbar_->GetHandle()) {
    return;
  }

  HMONITOR monitor =
      MonitorFromWindow(GetHandle(), MONITOR_DEFAULTTONEAREST);
  MONITORINFO monitor_info = {};
  monitor_info.cbSize = sizeof(MONITORINFO);
  if (!monitor || !GetMonitorInfo(monitor, &monitor_info)) {
    return;
  }

  UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  if (dpi == 0) {
    dpi = 96;
  }

  const int margin = MulDiv(12, dpi, 96);
  int width = MulDiv(96, dpi, 96);
  int height = MulDiv(640, dpi, 96);
  const int work_width =
      monitor_info.rcWork.right - monitor_info.rcWork.left;
  const int work_height =
      monitor_info.rcWork.bottom - monitor_info.rcWork.top;
  const int max_width =
      std::max(MulDiv(72, dpi, 96), work_width - margin * 2);
  const int max_height =
      std::max(MulDiv(240, dpi, 96), work_height - margin * 2);
  if (width > max_width) {
    width = max_width;
  }
  if (height > max_height) {
    height = max_height;
  }

  const int x = monitor_info.rcWork.left + margin;
  const int y =
      monitor_info.rcWork.top + std::max(0, (work_height - height) / 2);
  toolbar_->PlacePhysical(x, y, width, height);
}

void FlutterWindow::RestoreMainWindow() {
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return;
  }
  if (toolbar_mode_) {
    toolbar_mode_ = false;
    const bool has_restore_rect = toolbar_restore_rect_.right > toolbar_restore_rect_.left &&
                                  toolbar_restore_rect_.bottom > toolbar_restore_rect_.top;
    if (toolbar_restore_maximized_) {
      ShowWindow(hwnd, SW_RESTORE);
      ShowWindow(hwnd, SW_MAXIMIZE);
    } else if (has_restore_rect) {
      ShowWindow(hwnd, SW_RESTORE);
      SetWindowPos(hwnd, nullptr, toolbar_restore_rect_.left, toolbar_restore_rect_.top,
                   toolbar_restore_rect_.right - toolbar_restore_rect_.left,
                   toolbar_restore_rect_.bottom - toolbar_restore_rect_.top,
                   SWP_NOZORDER | SWP_NOACTIVATE);
      ShowWindow(hwnd, SW_SHOW);
    } else if (toolbar_placement_.length == sizeof(WINDOWPLACEMENT)) {
      SetWindowPlacement(hwnd, &toolbar_placement_);
    } else if (IsIconic(hwnd)) {
      ShowWindow(hwnd, SW_RESTORE);
    } else {
      ShowWindow(hwnd, SW_SHOW);
    }
    toolbar_placement_ = {};
    toolbar_restore_rect_ = {};
    toolbar_restore_maximized_ = false;
  } else if (IsIconic(hwnd)) {
    ShowWindow(hwnd, SW_RESTORE);
  } else {
    ShowWindow(hwnd, SW_SHOW);
  }
  SetForegroundWindow(hwnd);
}

void FlutterWindow::MinimizeMainWindow() {
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return;
  }
  if (!toolbar_mode_) {
    GetWindowRect(hwnd, &toolbar_restore_rect_);
    toolbar_restore_maximized_ = IsZoomed(hwnd) != 0;
    toolbar_placement_ = {};
    toolbar_placement_.length = sizeof(WINDOWPLACEMENT);
    if (!GetWindowPlacement(hwnd, &toolbar_placement_)) {
      toolbar_placement_ = {};
    }
    RECT normal = {};
    if (toolbar_placement_.length == sizeof(WINDOWPLACEMENT)) {
      normal = toolbar_placement_.rcNormalPosition;
    } else {
      GetWindowRect(hwnd, &normal);
    }
    if (IsIconic(hwnd) || IsZoomed(hwnd)) {
      ShowWindow(hwnd, SW_RESTORE);
    }
    const int virtual_right = GetSystemMetrics(SM_XVIRTUALSCREEN) +
                              GetSystemMetrics(SM_CXVIRTUALSCREEN);
    const int margin = MulDiv(32, FlutterDesktopGetDpiForMonitor(
                                        MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST)),
                              96);
    SetWindowPos(hwnd, nullptr, virtual_right + margin,
                 GetSystemMetrics(SM_YVIRTUALSCREEN), normal.right - normal.left,
                 normal.bottom - normal.top, SWP_NOZORDER | SWP_NOACTIVATE);
    toolbar_mode_ = true;
  }
  ShowToolbar();
}

void FlutterWindow::HandleWindowCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (call.method_name() == "minimize" ||
      call.method_name() == "compact") {
    MinimizeMainWindow();
    result->Success();
  } else if (call.method_name() == "restore") {
    RestoreMainWindow();
    result->Success();
  } else if (call.method_name() == "toolbarState" && call.arguments()) {
    toolbar_state_ = *call.arguments();
    if (toolbar_) {
      toolbar_->SetState(*toolbar_state_);
    }
    result->Success();
  } else {
    result->NotImplemented();
  }
}

void FlutterWindow::HandleToolbarCall(
    const std::string& method, const flutter::EncodableMap& arguments) {
  // The native toolbar sends these two actions directly rather than wrapping
  // them in a command map. Handle both forms so restore/minimize always work.
  if (method == "restoreMain") {
    RestoreMainWindow();
    return;
  }
  if (method == "minimizeMain") {
    MinimizeMainWindow();
    return;
  }
  if (method == "toolbarReady") {
    if (window_channel_) {
      window_channel_->InvokeMethod("toolbarReady", nullptr);
    }
    return;
  }
  if (method != "command") {
    return;
  }

  std::string action;
  const auto action_it =
      arguments.find(flutter::EncodableValue(std::string("action")));
  if (action_it != arguments.end()) {
    const auto* value = std::get_if<std::string>(&action_it->second);
    if (value) {
      action = *value;
    }
  }

  if (action == "restoreMain") {
    RestoreMainWindow();
    return;
  }
  if (action == "minimizeMain") {
    MinimizeMainWindow();
    return;
  }
  if (window_channel_) {
    window_channel_->InvokeMethod(
        "command", std::make_unique<flutter::EncodableValue>(arguments));
  }
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  if (message == WM_SYSCOMMAND) {
    const WPARAM command = wparam & 0xFFF0;
    if (command == SC_MINIMIZE) {
      MinimizeMainWindow();
      return 0;
    }
    if (command == SC_RESTORE && toolbar_mode_) {
      RestoreMainWindow();
      return 0;
    }
  }

  switch (message) {
    case WM_SIZE:
      if (wparam == SIZE_MINIMIZED) {
        PostMessage(hwnd, kShowToolbarMessage, 0, 0);
      } else if (wparam == SIZE_RESTORED || wparam == SIZE_MAXIMIZED) {
        ShowToolbar();
      }
      break;
    case kShowToolbarMessage:
      if (IsIconic(hwnd)) {
        // A real minimize (for example Win+D) would stop Flutter rendering and
        // break camera capture. Restore it, then switch to the off-screen
        // toolbar layout instead.
        ShowWindow(hwnd, SW_RESTORE);
        MinimizeMainWindow();
      } else {
        ShowToolbar();
      }
      return 0;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
