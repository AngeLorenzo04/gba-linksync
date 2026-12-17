#include "flutter_window.h"

#include <atomic>
#include <cstdint>
#include <cstring>
#include <optional>

#include "flutter/generated_plugin_registrant.h"

namespace {

constexpr size_t kGbaWidth = 240;
constexpr size_t kGbaHeight = 160;
constexpr size_t kGbaRgbaBytes = kGbaWidth * kGbaHeight * 4;

struct GbaWinTripleBuffer {
  uint8_t buffers[3][kGbaRgbaBytes];
  FlutterDesktopPixelBuffer descriptors[3];
  std::atomic<int> ready_idx{0};
  int write_idx = 1;

  GbaWinTripleBuffer() {
    std::memset(buffers, 0, sizeof(buffers));
    for (int b = 0; b < 3; ++b) {
      for (size_t i = 3; i < kGbaRgbaBytes; i += 4) {
        buffers[b][i] = 0xFF;
      }
      descriptors[b].buffer = buffers[b];
      descriptors[b].width = kGbaWidth;
      descriptors[b].height = kGbaHeight;
      descriptors[b].release_callback = nullptr;
      descriptors[b].release_context = nullptr;
    }
  }
};

GbaWinTripleBuffer g_win_video_buf;
FlutterDesktopTextureRegistrarRef g_win_texture_registrar = nullptr;
int64_t g_win_texture_id = -1;
std::atomic<bool> g_win_texture_alive{false};

const FlutterDesktopPixelBuffer* CopyGbaPixelBuffer(size_t /*width*/,
                                                    size_t /*height*/,
                                                    void* /*user_data*/) {
  const int idx = g_win_video_buf.ready_idx.load(std::memory_order_acquire);
  return &g_win_video_buf.descriptors[idx];
}

}  // namespace

// Exported direct C entry point callable from our dedicated Windows C emulation thread
// or Dart leaf FFI (lock-free triple-buffered zero-copy GPU texture presentation).
extern "C" __declspec(dllexport) void gba_linksync_present_frame(
    const uint8_t* rgba) {
  if (!rgba || !g_win_texture_alive.load(std::memory_order_acquire) ||
      !g_win_texture_registrar || g_win_texture_id < 0) {
    return;
  }
  const int w = g_win_video_buf.write_idx;
  std::memcpy(g_win_video_buf.buffers[w], rgba, kGbaRgbaBytes);
  g_win_video_buf.ready_idx.store(w, std::memory_order_release);
  g_win_video_buf.write_idx = (w + 1) % 3;
  FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(
      g_win_texture_registrar, g_win_texture_id);
}

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

void FlutterWindow::InitVideoTexture() {
  if (!flutter_controller_ || !flutter_controller_->engine()) {
    return;
  }
  auto* registrar_ref =
      flutter_controller_->engine()->GetRegistrarForPlugin("GbaLinkSync");
  if (!registrar_ref) {
    return;
  }
  texture_registrar_ =
      FlutterDesktopPluginRegistrarGetTextureRegistrar(registrar_ref);
  if (!texture_registrar_) {
    return;
  }

  FlutterDesktopTextureInfo info = {};
  info.type = kFlutterDesktopPixelBufferTexture;
  info.pixel_buffer_config.callback = CopyGbaPixelBuffer;
  info.pixel_buffer_config.user_data = nullptr;

  video_texture_id_ = FlutterDesktopTextureRegistrarRegisterExternalTexture(
      texture_registrar_, &info);
  if (video_texture_id_ >= 0) {
    g_win_texture_registrar = texture_registrar_;
    g_win_texture_id = video_texture_id_;
    g_win_texture_alive.store(true, std::memory_order_release);
  }
}

void FlutterWindow::DisposeVideoTexture() {
  g_win_texture_alive.store(false, std::memory_order_release);
  g_win_texture_registrar = nullptr;
  g_win_texture_id = -1;
  if (texture_registrar_ && video_texture_id_ >= 0) {
    FlutterDesktopTextureRegistrarUnregisterExternalTexture(
        texture_registrar_, video_texture_id_, nullptr, nullptr);
  }
  video_texture_id_ = -1;
  texture_registrar_ = nullptr;
}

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

  InitVideoTexture();

  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "gba_linksync/window",
          &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() == "setFullscreen") {
          bool enable = false;
          if (const auto* b = std::get_if<bool>(call.arguments())) {
            enable = *b;
          }
          SetFullscreen(enable);
          result->Success(flutter::EncodableValue(enable));
        } else if (call.method_name() == "getVideoTextureId") {
          result->Success(flutter::EncodableValue(video_texture_id_));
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

void FlutterWindow::SetFullscreen(bool enable) {
  if (is_fullscreen_ == enable) {
    return;
  }
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return;
  }
  DWORD style = GetWindowLong(hwnd, GWL_STYLE);
  if (enable) {
    MONITORINFO mi = {sizeof(mi)};
    if (GetWindowPlacement(hwnd, &prev_placement_) &&
        GetMonitorInfo(MonitorFromWindow(hwnd, MONITOR_DEFAULTTOPRIMARY), &mi)) {
      SetWindowLong(hwnd, GWL_STYLE, style & ~WS_OVERLAPPEDWINDOW);
      SetWindowPos(hwnd, HWND_TOP,
                   mi.rcMonitor.left, mi.rcMonitor.top,
                   mi.rcMonitor.right - mi.rcMonitor.left,
                   mi.rcMonitor.bottom - mi.rcMonitor.top,
                   SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
      is_fullscreen_ = true;
    }
  } else {
    SetWindowLong(hwnd, GWL_STYLE, style | WS_OVERLAPPEDWINDOW);
    SetWindowPlacement(hwnd, &prev_placement_);
    SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER |
                     SWP_FRAMECHANGED);
    is_fullscreen_ = false;
  }
}

void FlutterWindow::OnDestroy() {
  DisposeVideoTexture();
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
