#include "toolbar_window.h"

#include <flutter_windows.h>

ToolbarWindow::ToolbarWindow(const flutter::DartProject& project,
                             Callback callback)
    : project_(project), callback_(std::move(callback)) {}

ToolbarWindow::~ToolbarWindow() {
  Destroy();
}

DWORD ToolbarWindow::GetWindowStyle() const {
  return WS_POPUP;
}

DWORD ToolbarWindow::GetWindowExStyle() const {
  return WS_EX_TOPMOST | WS_EX_TOOLWINDOW;
}

int ToolbarWindow::GetShowCommand() const {
  return SW_SHOWNOACTIVATE;
}

bool ToolbarWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  // The toolbar only uses Flutter widgets and the window MethodChannel.
  // Do not register the app plugins on this second engine: plugins such as
  // flutter_webrtc keep process-wide state and must only be registered once.
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "camboard/window",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "toolbarReady") {
          ready_ = true;
          SendState();
          callback_("toolbarReady", flutter::EncodableMap());
          result->Success();
          return;
        }
        if (call.method_name() == "command") {
          const auto* arguments =
              std::get_if<flutter::EncodableMap>(call.arguments());
          if (!arguments) {
            result->NotImplemented();
            return;
          }
          callback_("command", *arguments);
          result->Success();
          return;
        }
        result->NotImplemented();
      });

  return true;
}

void ToolbarWindow::OnDestroy() {
  ready_ = false;
  channel_.reset();
  flutter_controller_.reset();
  Win32Window::OnDestroy();
}

void ToolbarWindow::SetState(const flutter::EncodableValue& state) {
  pending_state_ = state;
  SendState();
}

void ToolbarWindow::SendState() {
  if (!ready_ || !channel_ || !pending_state_) {
    return;
  }
  channel_->InvokeMethod(
      "state", std::make_unique<flutter::EncodableValue>(*pending_state_));
}

void ToolbarWindow::PlacePhysical(int x, int y, int width, int height) {
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return;
  }
  SetWindowPos(hwnd, HWND_TOPMOST, x, y, width, height, SWP_NOACTIVATE);
}

LRESULT ToolbarWindow::MessageHandler(HWND hwnd, UINT const message,
                                      WPARAM const wparam,
                                      LPARAM const lparam) noexcept {
  if (message == WM_SYSCOMMAND && (wparam & 0xFFF0) == SC_CLOSE) {
    return 0;
  }
  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
