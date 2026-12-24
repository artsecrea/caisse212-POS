#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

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

  // Our own fullscreen. window_manager's setFullScreen strips the frame off a
  // window that is still maximized and then nudges its size from Dart, which
  // left the Flutter view out of step with the window: the till drew but
  // stopped answering taps. Restore first, then cover the monitor, the way
  // Chromium does it.
  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "caisse212/window",
          &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "setFullScreen") {
          const auto* on = std::get_if<bool>(call.arguments());
          if (on == nullptr) {
            result->Error("bad_args", "expected a bool");
            return;
          }
          SetFullScreen(*on);
          result->Success(flutter::EncodableValue(is_fullscreen_));
        } else if (call.method_name() == "isFullScreen") {
          result->Success(flutter::EncodableValue(is_fullscreen_));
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

void FlutterWindow::SetFullScreen(bool fullscreen) {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr || fullscreen == is_fullscreen_) return;

  if (fullscreen) {
    saved_maximized_ = ::IsZoomed(hwnd) != 0;
    // A maximized window keeps WS_MAXIMIZE and its maximized geometry; strip
    // the frame from that and Windows and Flutter disagree about the client
    // area. Leave the maximized state first.
    if (saved_maximized_) ::SendMessage(hwnd, WM_SYSCOMMAND, SC_RESTORE, 0);
    saved_style_ = ::GetWindowLong(hwnd, GWL_STYLE);
    saved_ex_style_ = ::GetWindowLong(hwnd, GWL_EXSTYLE);
    ::GetWindowRect(hwnd, &saved_rect_);

    ::SetWindowLong(hwnd, GWL_STYLE,
                    saved_style_ & ~(WS_CAPTION | WS_THICKFRAME));
    ::SetWindowLong(hwnd, GWL_EXSTYLE,
                    saved_ex_style_ & ~(WS_EX_DLGMODALFRAME | WS_EX_WINDOWEDGE |
                                        WS_EX_CLIENTEDGE | WS_EX_STATICEDGE));
    MONITORINFO monitor = {};
    monitor.cbSize = sizeof(monitor);
    ::GetMonitorInfo(::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST),
                     &monitor);
    const RECT& r = monitor.rcMonitor;
    ::SetWindowPos(hwnd, HWND_TOP, r.left, r.top, r.right - r.left,
                   r.bottom - r.top,
                   SWP_NOOWNERZORDER | SWP_FRAMECHANGED | SWP_SHOWWINDOW);
  } else {
    ::SetWindowLong(hwnd, GWL_STYLE, saved_style_);
    ::SetWindowLong(hwnd, GWL_EXSTYLE, saved_ex_style_);
    ::SetWindowPos(hwnd, nullptr, saved_rect_.left, saved_rect_.top,
                   saved_rect_.right - saved_rect_.left,
                   saved_rect_.bottom - saved_rect_.top,
                   SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_FRAMECHANGED |
                       SWP_SHOWWINDOW);
    if (saved_maximized_) ::SendMessage(hwnd, WM_SYSCOMMAND, SC_MAXIMIZE, 0);
  }
  is_fullscreen_ = fullscreen;

  // WM_SIZE normally resizes the Flutter view; do it again so the view and its
  // hit-testing always match the final client area, then repaint.
  if (flutter_controller_ && flutter_controller_->view()) {
    HWND view = flutter_controller_->view()->GetNativeWindow();
    RECT client;
    ::GetClientRect(hwnd, &client);
    ::MoveWindow(view, client.left, client.top, client.right - client.left,
                 client.bottom - client.top, TRUE);
    ::SetFocus(view);
    flutter_controller_->ForceRedraw();
  }
}

void FlutterWindow::OnDestroy() {
  window_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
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

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
