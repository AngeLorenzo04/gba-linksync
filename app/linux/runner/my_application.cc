#include "my_application.h"

#include <atomic>
#include <cstdint>
#include <cstring>

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"

// --- Triple-buffered lock-free FlPixelBufferTexture for zero-copy 60Hz+ GBA rendering ---
static constexpr uint32_t kGbaWidth = 240;
static constexpr uint32_t kGbaHeight = 160;
static constexpr size_t kGbaRgbaBytes = kGbaWidth * kGbaHeight * 4;

struct _GbaVideoTexture {
  FlPixelBufferTexture parent_instance;
  uint8_t buffers[3][kGbaRgbaBytes];
  std::atomic<int> ready_idx;
  int write_idx;
};

G_DECLARE_FINAL_TYPE(GbaVideoTexture,
                     gba_video_texture,
                     GBA,
                     VIDEO_TEXTURE,
                     FlPixelBufferTexture)

G_DEFINE_TYPE(GbaVideoTexture,
              gba_video_texture,
              fl_pixel_buffer_texture_get_type())

static gboolean gba_video_texture_copy_pixels(FlPixelBufferTexture* texture,
                                              const uint8_t** out_buffer,
                                              uint32_t* width,
                                              uint32_t* height,
                                              GError** error) {
  (void)error;
  GbaVideoTexture* self = GBA_VIDEO_TEXTURE(texture);
  const int idx = self->ready_idx.load(std::memory_order_acquire);
  *out_buffer = self->buffers[idx];
  *width = kGbaWidth;
  *height = kGbaHeight;
  return TRUE;
}

static void gba_video_texture_class_init(GbaVideoTextureClass* klass) {
  FL_PIXEL_BUFFER_TEXTURE_CLASS(klass)->copy_pixels =
      gba_video_texture_copy_pixels;
}

static void gba_video_texture_init(GbaVideoTexture* self) {
  memset(self->buffers, 0, sizeof(self->buffers));
  for (int b = 0; b < 3; ++b) {
    for (size_t i = 3; i < kGbaRgbaBytes; i += 4) {
      self->buffers[b][i] = 0xFF;
    }
  }
  self->ready_idx.store(0, std::memory_order_relaxed);
  self->write_idx = 1;
}

static GbaVideoTexture* gba_video_texture_new() {
  return GBA_VIDEO_TEXTURE(g_object_new(gba_video_texture_get_type(), nullptr));
}

static FlTextureRegistrar* g_texture_registrar = nullptr;
static GbaVideoTexture* g_video_texture = nullptr;
static int64_t g_video_texture_id = -1;
static std::atomic<bool> g_frame_notify_pending{false};
static std::atomic<bool> g_texture_alive{false};

static gboolean gba_notify_texture_on_main_thread(gpointer user_data) {
  (void)user_data;
  g_frame_notify_pending.store(false, std::memory_order_release);
  if (g_texture_alive.load(std::memory_order_acquire) && g_texture_registrar &&
      g_video_texture) {
    fl_texture_registrar_mark_texture_frame_available(
        g_texture_registrar, FL_TEXTURE(g_video_texture));
  }
  return G_SOURCE_REMOVE;
}

// Exported direct C entry point callable safely from EITHER the GTK main thread
// OR our dedicated native C emulation pthread (~15us memcpy, lock-free triple buffer,
// coalesced high-priority GLib main-loop notification).
extern "C" __attribute__((visibility("default"))) void
gba_linksync_present_frame(const uint8_t* rgba) {
  if (!rgba || !g_texture_alive.load(std::memory_order_acquire) ||
      !g_video_texture || !g_texture_registrar) {
    return;
  }
  const int w = g_video_texture->write_idx;
  memcpy(g_video_texture->buffers[w], rgba, kGbaRgbaBytes);
  g_video_texture->ready_idx.store(w, std::memory_order_release);
  g_video_texture->write_idx = (w + 1) % 3;
  if (!g_frame_notify_pending.exchange(true, std::memory_order_acq_rel)) {
    g_main_context_invoke_full(nullptr, G_PRIORITY_HIGH_IDLE,
                               gba_notify_texture_on_main_thread, nullptr,
                               nullptr);
  }
}

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  FlMethodChannel* window_channel;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static void window_method_call_cb(FlMethodChannel* channel,
                                  FlMethodCall* method_call,
                                  gpointer user_data) {
  (void)channel;
  GtkWindow* window = GTK_WINDOW(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  g_autoptr(FlMethodResponse) response = nullptr;

  if (strcmp(method, "setFullscreen") == 0) {
    FlValue* args = fl_method_call_get_args(method_call);
    gboolean enable =
        (fl_value_get_type(args) == FL_VALUE_TYPE_BOOL) && fl_value_get_bool(args);
    if (enable) {
      gtk_window_fullscreen(window);
    } else {
      gtk_window_unfullscreen(window);
    }
    response = FL_METHOD_RESPONSE(
        fl_method_success_response_new(fl_value_new_bool(enable)));
  } else if (strcmp(method, "getVideoTextureId") == 0) {
    response = FL_METHOD_RESPONSE(
        fl_method_success_response_new(fl_value_new_int(g_video_texture_id)));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(method_call, response, nullptr);
}

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland assume the header bar will work (may need changing
  // if future cases occur).
  gboolean use_header_bar = TRUE;
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
    }
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "GBA LinkSync");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "GBA LinkSync");
  }

  gtk_window_set_default_size(window, 1280, 720);
  gtk_window_set_icon_name(window, "gba-linksync");

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  FlEngine* engine = fl_view_get_engine(view);

  g_texture_registrar = fl_engine_get_texture_registrar(engine);
  if (g_texture_registrar) {
    g_video_texture = gba_video_texture_new();
    if (fl_texture_registrar_register_texture(g_texture_registrar,
                                              FL_TEXTURE(g_video_texture))) {
      g_video_texture_id = fl_texture_get_id(FL_TEXTURE(g_video_texture));
      g_texture_alive.store(true, std::memory_order_release);
    }
  }

  self->window_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(engine), "gba_linksync/window",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      self->window_channel, window_method_call_cb, window, nullptr);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_texture_alive.store(false, std::memory_order_release);
  if (g_texture_registrar && g_video_texture) {
    fl_texture_registrar_unregister_texture(g_texture_registrar,
                                            FL_TEXTURE(g_video_texture));
  }
  g_clear_object(&g_video_texture);
  g_texture_registrar = nullptr;
  g_video_texture_id = -1;
  g_clear_object(&self->window_channel);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
