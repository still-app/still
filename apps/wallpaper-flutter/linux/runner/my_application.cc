#include "my_application.h"
#include "desktop_widgets.h"
#include "root_instance.h"
#include "../../native/data_maintenance_barrier.h"

#include <flutter_linux/flutter_linux.h>
#include <glib/gstdio.h>
#include <cerrno>
#include <cstring>
#include <fstream>
#include <limits>
#include <memory>
#include <sstream>
#include <string>
#include <vector>

#include "flutter/generated_plugin_registrant.h"

// GtkStatusIcon is the only tray API available in the stock GTK3 runtime
// without adding a desktop-specific AppIndicator dependency.
#if defined(__GNUC__)
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wdeprecated-declarations"
#endif

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  GtkWindow* window;
  FlMethodChannel *window_channel, *platform_channel;
  DesktopWidgetHost* desktop_widgets;
  GDBusConnection* system_bus;
  guint sleep_subscription, quitting_engines, quit_warning_source, data_maintenance_timeout;
  GtkStatusIcon* status_icon;
  GtkWidget *status_menu, *quit_error_dialog;
  gboolean chinese_ui, start_hidden, application_ready, owns_data_root,
           quit_request_pending, quitting, quit_windows_destroyed, quit_completed, maximized;
  RootInstance* root_instance;
  std::vector<PendingExternalCommand>* pending_commands;
  DataMaintenanceBarrier* data_barrier;
  GCancellable* external_command_cancellable;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

namespace {

void invoke_system_event(MyApplication* self, const gchar* method) {
  if (self->window_channel)
    fl_method_channel_invoke_method(self->window_channel, method, nullptr, nullptr, nullptr, nullptr);
}
void notify_window_visibility(MyApplication* self, gboolean visible) {
  if (!self->window_channel) return;
  g_autoptr(FlValue) map = fl_value_new_map();
  fl_value_set_string_take(map, "visible", fl_value_new_bool(visible));
  fl_method_channel_invoke_method(self->window_channel, "windowVisibilityChanged", map, nullptr, nullptr, nullptr);
}
void invoke_tray_action(MyApplication* self, const gchar* action) {
  if (!self->window_channel || !action) return;
  g_autoptr(FlValue) v = fl_value_new_string(action);
  fl_method_channel_invoke_method(self->window_channel, "trayAction", v, nullptr, nullptr, nullptr);
}
void respond_error(FlMethodCall* call, const gchar* code, const gchar* msg) {
  fl_method_call_respond_error(call, code, msg, nullptr, nullptr);
}
FlValue* lookup_map(FlValue* map, const gchar* key) {
  return (map && fl_value_get_type(map) == FL_VALUE_TYPE_MAP) ? fl_value_lookup_string(map, key) : nullptr;
}

struct ExternalCommandReply {
  GWeakRef application;
  DataMaintenanceBarrier::Ticket ticket;
  ExternalCommandReply(MyApplication* self, DataMaintenanceBarrier::Ticket value) : ticket(value) {
    g_weak_ref_init(&application, G_OBJECT(self));
  }
  ~ExternalCommandReply() { g_weak_ref_clear(&application); }
};

void external_command_complete(GObject* src, GAsyncResult* res, gpointer data) {
  std::unique_ptr<ExternalCommandReply> reply(static_cast<ExternalCommandReply*>(data));
  g_autoptr(GError) error = nullptr;
  g_autoptr(FlMethodResponse) resp = fl_method_channel_invoke_method_finish(FL_METHOD_CHANNEL(src), res, &error);
  g_autoptr(MyApplication) self = static_cast<MyApplication*>(g_weak_ref_get(&reply->application));
  if (!self || !self->data_barrier) return;
  self->data_barrier->Complete(reply->ticket, resp && FL_IS_METHOD_SUCCESS_RESPONSE(resp),
      error ? error->message : "The Flutter external-command handler failed or is unavailable.");
}

void forward_external_command(MyApplication* self, PendingExternalCommand command) {
  if (!self->window_channel) {
    self->data_barrier->Complete(command.ticket, false, "The Flutter command handler is unavailable.");
    return;
  }
  g_autoptr(FlValue) values = fl_value_new_list();
  for (const auto& arg : command.arguments) fl_value_append_take(values, fl_value_new_string(arg.c_str()));
  fl_method_channel_invoke_method(self->window_channel, "externalCommand",
      values, self->external_command_cancellable, external_command_complete,
      new ExternalCommandReply(self, command.ticket));
}

gboolean data_maintenance_timeout(gpointer data) {
  auto* self = MY_APPLICATION(data);
  self->data_maintenance_timeout = 0;
  self->data_barrier->Timeout();
  return G_SOURCE_REMOVE;
}

void set_data_maintenance(MyApplication* self, FlMethodCall* call) {
  FlValue* val = fl_method_call_get_args(call);
  if (!val || fl_value_get_type(val) != FL_VALUE_TYPE_BOOL) {
    respond_error(call, "data_maintenance_failed", "Expected a maintenance boolean"); return;
  }
  if (!fl_value_get_bool(val)) {
    std::string error;
    if (!self->data_barrier->Open(&error)) respond_error(call, "data_maintenance_failed", error.c_str());
    else fl_method_call_respond_success(call, nullptr, nullptr);
    return;
  }
  if (self->data_barrier->waiting()) {
    respond_error(call, "data_maintenance_failed", "A data-maintenance barrier is already pending."); return;
  }
  const std::shared_ptr<FlMethodCall> resp(FL_METHOD_CALL(g_object_ref(call)), [](FlMethodCall* o) { g_object_unref(o); });
  self->data_barrier->Close([self, resp](bool ok, const std::string& err) {
    if (self->data_maintenance_timeout) { g_source_remove(self->data_maintenance_timeout); self->data_maintenance_timeout = 0; }
    if (ok) fl_method_call_respond_success(resp.get(), nullptr, nullptr);
    else respond_error(resp.get(), "data_maintenance_failed", err.c_str());
  });
  if (self->data_barrier->waiting()) self->data_maintenance_timeout = g_timeout_add(15000, data_maintenance_timeout, self);
}

void suspend_background_frames(MyApplication* self) {
  if (!self->start_hidden || !self->application_ready || !self->window) return;
  auto* view = FL_VIEW(gtk_bin_get_child(GTK_BIN(self->window)));
  g_autoptr(FlStringCodec) codec = fl_string_codec_new();
  g_autoptr(FlBasicMessageChannel) ch = fl_basic_message_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), "flutter/lifecycle", FL_MESSAGE_CODEC(codec));
  g_autoptr(FlValue) hidden = fl_value_new_string("AppLifecycleState.hidden");
  fl_basic_message_channel_send(ch, hidden, nullptr, nullptr, nullptr);
}

void monitor_changed_cb(GdkScreen*, gpointer d) {
  MyApplication* self = MY_APPLICATION(d);
  invoke_system_event(self, "displaysChanged");
  if (self->desktop_widgets) self->desktop_widgets->NotifyDisplaysChanged();
}

void prepare_for_sleep_cb(GDBusConnection*, const gchar*, const gchar*,
                          const gchar*, const gchar*, GVariant* params, gpointer d) {
  gboolean preparing = FALSE;
  g_variant_get(params, "(b)", &preparing);
  if (!preparing) invoke_system_event(MY_APPLICATION(d), "systemWake");
}

bool uses_chinese_ui() {
  const gchar* lang = g_getenv("LANG");
  return lang != nullptr && g_str_has_prefix(lang, "zh");
}
gchar* current_executable_path() { return g_file_read_link("/proc/self/exe", nullptr); }
gchar* startup_entry_path() { return g_build_filename(g_get_user_config_dir(), "autostart", "com.still.app.desktop", nullptr); }

std::string startup_argument(const gchar* value) {
  std::string cmd = "\"";
  for (const gchar* c = value; *c != '\0'; ++c) {
    if (*c == '\\' || *c == '"' || *c == '$' || *c == '`') cmd += '\\';
    if (*c == '%') cmd += '%';
    cmd += *c;
  }
  return cmd + '"';
}

gchar* startup_entry_contents(const gchar* executable, const gchar* data_root = nullptr) {
  std::string cmd = startup_argument(executable);
  if (data_root) cmd += " --portable-root " + startup_argument(data_root);
  cmd += " --background";
  g_autoptr(GKeyFile) e = g_key_file_new();
  g_key_file_set_string(e, "Desktop Entry", "Type", "Application"); g_key_file_set_string(e, "Desktop Entry", "Version", "1.0");
  g_key_file_set_string(e, "Desktop Entry", "Name", "Still"); g_key_file_set_string(e, "Desktop Entry", "Exec", cmd.c_str());
  g_key_file_set_string(e, "Desktop Entry", "TryExec", executable); g_key_file_set_boolean(e, "Desktop Entry", "Terminal", FALSE);
  g_key_file_set_boolean(e, "Desktop Entry", "X-GNOME-Autostart-enabled", TRUE);
  return g_key_file_to_data(e, nullptr, nullptr);
}

gboolean set_launch_at_startup(gboolean enabled, const gchar* data_root, GError** error);

bool startup_registration_matches(const gchar* actual, const gchar* executable, const gchar* data_root) {
  g_autoptr(GKeyFile) entry = g_key_file_new();
  if (!g_key_file_load_from_data(entry, actual, -1, G_KEY_FILE_NONE, nullptr)) return false;
  g_autofree gchar* command = g_key_file_get_string(entry, "Desktop Entry", "Exec", nullptr);
  if (!command) return false;
  gint count = 0;
  g_auto(GStrv) args = nullptr;
  if (!g_shell_parse_argv(command, &count, &args, nullptr) || count != 4) return false;
  for (gchar** v = args; *v; ++v) {
    std::string decoded;
    for (const char* p = *v; *p; ++p) {
      if (*p == '%') { if (p[1] != '%') return false; ++p; }
      decoded += *p;
    }
    g_free(*v);
    *v = g_strdup(decoded.c_str());
  }
  if (g_strcmp0(args[1], "--portable-root") || g_strcmp0(args[3], "--background") ||
      !RootInstance::SameFile(args[0], executable) || !RootInstance::SameDirectory(args[2], data_root)) return false;
  g_autofree gchar* expected = startup_entry_contents(args[0], args[2]);
  return g_strcmp0(actual, expected) == 0;
}

gboolean launch_at_startup_enabled(const gchar* data_root, GError** error) {
  g_autofree gchar* exe = current_executable_path();
  g_autofree gchar* path = startup_entry_path();
  if (!exe || !g_file_test(path, G_FILE_TEST_IS_REGULAR)) return FALSE;
  g_autofree gchar* legacy = startup_entry_contents(exe);
  g_autofree gchar* actual = nullptr;
  if (!g_file_get_contents(path, &actual, nullptr, error)) return FALSE;
  if (g_strcmp0(actual, legacy) == 0) return set_launch_at_startup(TRUE, data_root, error);
  return startup_registration_matches(actual, exe, data_root);
}

gboolean set_launch_at_startup(gboolean enabled, const gchar* data_root, GError** error) {
  g_autofree gchar* path = startup_entry_path();
  g_autofree gchar* exe = current_executable_path();
  if (!exe) { g_set_error_literal(error, G_FILE_ERROR, G_FILE_ERROR_FAILED, "Could not resolve the Still executable"); return FALSE; }
  if (!enabled) {
    if (!g_file_test(path, G_FILE_TEST_EXISTS)) return TRUE;
    g_autofree gchar* actual = nullptr;
    g_autofree gchar* legacy = startup_entry_contents(exe);
    if (!g_file_get_contents(path, &actual, nullptr, error)) return FALSE;
    if (!startup_registration_matches(actual, exe, data_root) && g_strcmp0(actual, legacy) != 0) return TRUE;
    if (g_remove(path) == 0) return TRUE;
    g_set_error(error, G_FILE_ERROR, g_file_error_from_errno(errno), "Could not remove the startup entry: %s", g_strerror(errno));
    return FALSE;
  }
  g_autofree gchar* dir = g_path_get_dirname(path);
  if (g_mkdir_with_parents(dir, 0700) != 0) {
    g_set_error(error, G_FILE_ERROR, g_file_error_from_errno(errno), "Could not create the autostart directory: %s", g_strerror(errno));
    return FALSE;
  }
  g_autofree gchar* contents = startup_entry_contents(exe, data_root);
  g_autofree gchar* temp = g_strdup_printf("%s.tmp", path);
  if (!g_file_set_contents(temp, contents, -1, error)) return FALSE;
  g_chmod(temp, 0600);
  if (g_rename(temp, path) == 0) return TRUE;
  g_set_error(error, G_FILE_ERROR, g_file_error_from_errno(errno), "Could not install the startup entry: %s", g_strerror(errno));
  g_remove(temp);
  return FALSE;
}

void show_main_window(MyApplication* self) {
  if (!self->window) return;
  self->start_hidden = FALSE;
  gtk_widget_show(GTK_WIDGET(self->window));
  gtk_window_present(self->window);
  notify_window_visibility(self, TRUE);
}
void destroy_desktop_widgets(MyApplication* self) {
  DesktopWidgetHost* host = self->desktop_widgets;
  self->desktop_widgets = nullptr;
  delete host;
}
void detach_method_handlers(MyApplication* self) {
  if (self->window_channel) fl_method_channel_set_method_call_handler(self->window_channel, nullptr, nullptr, nullptr);
  if (self->platform_channel) fl_method_channel_set_method_call_handler(self->platform_channel, nullptr, nullptr, nullptr);
  destroy_desktop_widgets(self);
}

void complete_quit_if_ready(MyApplication* self) {
  if (!self->quit_windows_destroyed || self->quitting_engines || self->quit_completed) return;
  self->quit_completed = TRUE;
  if (self->quit_warning_source) { g_source_remove(self->quit_warning_source); self->quit_warning_source = 0; }
  g_application_quit(G_APPLICATION(self));
  g_application_release(G_APPLICATION(self));
}
gboolean engine_released_on_main(gpointer d) {
  MyApplication* self = MY_APPLICATION(d);
  --self->quitting_engines;
  complete_quit_if_ready(self);
  return G_SOURCE_REMOVE;
}
void quitting_engine_released(gpointer d, GObject*) { g_idle_add_full(G_PRIORITY_DEFAULT, engine_released_on_main, d, g_object_unref); }
gboolean quit_still_waiting(gpointer d) {
  MyApplication* self = MY_APPLICATION(d);
  self->quit_warning_source = 0;
  g_warning("Still is waiting for %u Flutter engine(s) to finish shutdown; the data directory remains locked.", self->quitting_engines);
  return G_SOURCE_REMOVE;
}

gboolean finish_quit(gpointer data);

void native_shutdown_error_response(GtkDialog* dlg, gint resp, gpointer d) {
  auto* self = MY_APPLICATION(d);
  if (resp != GTK_RESPONSE_APPLY) { gtk_widget_hide(GTK_WIDGET(dlg)); return; }
  gtk_widget_destroy(GTK_WIDGET(dlg));
  g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, finish_quit, g_object_ref(self), g_object_unref);
}

void show_native_shutdown_error(MyApplication* self, const gchar* detail) {
  if (self->quit_warning_source) { g_source_remove(self->quit_warning_source); self->quit_warning_source = 0; }
  self->quit_error_dialog = gtk_message_dialog_new(self->window,
      GTK_DIALOG_DESTROY_WITH_PARENT, GTK_MESSAGE_WARNING, GTK_BUTTONS_NONE, "%s",
      self->chinese_ui ? "数据已保存，渲染器尚未安全退出。Still 将保留数据目录锁。"
                       : "Data is saved, but the renderer has not stopped safely. Still will keep the data directory locked.");
  gtk_message_dialog_format_secondary_text(GTK_MESSAGE_DIALOG(self->quit_error_dialog), "%s", detail);
  gtk_dialog_add_button(GTK_DIALOG(self->quit_error_dialog), self->chinese_ui ? "关闭提示" : "Dismiss", GTK_RESPONSE_CLOSE);
  gtk_dialog_add_button(GTK_DIALOG(self->quit_error_dialog), self->chinese_ui ? "重试退出" : "Retry quit", GTK_RESPONSE_APPLY);
  g_object_add_weak_pointer(G_OBJECT(self->quit_error_dialog), reinterpret_cast<gpointer*>(&self->quit_error_dialog));
  g_signal_connect(self->quit_error_dialog, "response", G_CALLBACK(native_shutdown_error_response), self);
  gtk_widget_show(self->quit_error_dialog);
}

gboolean finish_quit(gpointer data) {
  MyApplication* self = MY_APPLICATION(data);
  if (self->quit_windows_destroyed) return G_SOURCE_REMOVE;
  if (self->root_instance) self->root_instance->StopAccepting();
  g_autoptr(GList) windows = g_list_copy(gtk_application_get_windows(GTK_APPLICATION(self)));
  for (GList* item = windows; item; item = item->next) g_object_ref(item->data);
  for (GList* item = windows; item; item = item->next) {
    auto* view = gtk_bin_get_child(GTK_BIN(item->data));
    if (!view || !FL_IS_VIEW(view)) continue;
    auto* engine = fl_view_get_engine(FL_VIEW(view));
    g_autoptr(GError) error = nullptr;
    if (engine && !fl_engine_shutdown(engine, &error)) {
      const gchar* detail = error ? error->message : "Flutter engine shutdown failed";
      g_warning("Still retained its window and data lock: %s", detail);
      show_native_shutdown_error(self, detail);
      for (GList* held = windows; held; held = held->next) g_object_unref(held->data);
      return G_SOURCE_REMOVE;
    }
  }
  detach_method_handlers(self);
  for (GList* item = windows; item; item = item->next) {
    auto* view = gtk_bin_get_child(GTK_BIN(item->data));
    if (view && FL_IS_VIEW(view)) if (auto* engine = fl_view_get_engine(FL_VIEW(view))) {
      ++self->quitting_engines; g_object_weak_ref(G_OBJECT(engine), quitting_engine_released, g_object_ref(self));
    }
  }
  for (GList* item = windows; item; item = item->next) {
    auto* win = GTK_WINDOW(item->data);
    g_signal_handlers_disconnect_by_data(gdk_display_get_default_screen(gtk_widget_get_display(GTK_WIDGET(win))), self);
    if (auto* view = gtk_bin_get_child(GTK_BIN(win))) g_signal_handlers_disconnect_by_data(view, self);
    g_signal_handlers_disconnect_by_data(win, self); gtk_window_set_application(win, nullptr);
    gtk_widget_destroy(GTK_WIDGET(win)); g_object_unref(win);
  }
  self->quit_windows_destroyed = TRUE; complete_quit_if_ready(self); return G_SOURCE_REMOVE;
}

void begin_native_quit(MyApplication* self) {
  if (self->quitting) return;
  self->quitting = TRUE;
  if (self->quit_error_dialog) gtk_widget_destroy(self->quit_error_dialog);
  self->data_barrier->Stop(); g_cancellable_cancel(self->external_command_cancellable);
  if (self->root_instance) self->root_instance->StopAccepting();
  g_application_hold(G_APPLICATION(self));
  self->quit_warning_source = g_timeout_add_seconds_full(G_PRIORITY_DEFAULT, 10, quit_still_waiting, g_object_ref(self), g_object_unref);
  g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, finish_quit, g_object_ref(self), g_object_unref);
}

void prepare_to_quit_complete(GObject* src, GAsyncResult* res, gpointer data) {
  g_autoptr(MyApplication) self = MY_APPLICATION(data);
  g_autoptr(GError) error = nullptr;
  g_autoptr(FlMethodResponse) resp = fl_method_channel_invoke_method_finish(FL_METHOD_CHANNEL(src), res, &error);
  self->quit_request_pending = FALSE;
  if (resp && FL_IS_METHOD_SUCCESS_RESPONSE(resp)) { begin_native_quit(self); return; }
  const gchar* detail = error ? error->message : "The data-session shutdown handler failed or is unavailable.";
  g_warning("Still did not quit: %s", detail);
  if (!self->quit_error_dialog) {
    self->quit_error_dialog = gtk_message_dialog_new(self->window,
        GTK_DIALOG_DESTROY_WITH_PARENT, GTK_MESSAGE_WARNING, GTK_BUTTONS_CLOSE, "%s",
        self->chinese_ui ? "数据尚未安全保存，Still 已保留运行。请稍后再次退出。"
                         : "Still could not finish saving its data and is still running. Try quitting again.");
    gtk_message_dialog_format_secondary_text(GTK_MESSAGE_DIALOG(self->quit_error_dialog), "%s", detail);
    g_object_add_weak_pointer(G_OBJECT(self->quit_error_dialog), reinterpret_cast<gpointer*>(&self->quit_error_dialog));
    g_signal_connect_swapped(self->quit_error_dialog, "response", G_CALLBACK(gtk_widget_destroy), self->quit_error_dialog);
    gtk_widget_show(self->quit_error_dialog);
  }
}

void request_quit(MyApplication* self) {
  if (self->quitting) {
    if (!self->quit_windows_destroyed && self->quit_error_dialog) {
      gtk_widget_destroy(self->quit_error_dialog);
      g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, finish_quit, g_object_ref(self), g_object_unref);
    }
    return;
  }
  if (self->quit_request_pending) return;
  if (!self->owns_data_root) { begin_native_quit(self); return; }
  if (!self->window_channel) { g_warning("Still cannot quit safely because the shutdown channel is unavailable."); return; }
  self->quit_request_pending = TRUE;
  fl_method_channel_invoke_method(self->window_channel, "prepareToQuit", nullptr, nullptr, prepare_to_quit_complete, g_object_ref(self));
}

void status_icon_activate_cb(GtkStatusIcon*, gpointer d) { show_main_window(MY_APPLICATION(d)); }
void status_show_cb(GtkMenuItem*, gpointer d) { show_main_window(MY_APPLICATION(d)); }
void status_next_cb(GtkMenuItem*, gpointer d) { invoke_tray_action(MY_APPLICATION(d), "next_wallpaper"); }
void status_toggle_cb(GtkMenuItem*, gpointer d) { invoke_tray_action(MY_APPLICATION(d), "toggle_playback"); }
void status_favorite_cb(GtkMenuItem*, gpointer d) { invoke_tray_action(MY_APPLICATION(d), "favorite_current"); }
void status_quit_cb(GtkMenuItem*, gpointer d) { request_quit(MY_APPLICATION(d)); }
void status_icon_popup_cb(GtkStatusIcon* icon, guint btn, guint time, gpointer d) {
  gtk_menu_popup(GTK_MENU(MY_APPLICATION(d)->status_menu), nullptr, nullptr, gtk_status_icon_position_menu, icon, btn, time);
}
void close_or_hide_window(MyApplication* self) {
  if (!self->owns_data_root || !self->status_icon || !gtk_status_icon_is_embedded(self->status_icon)) { request_quit(self); return; }
  if (self->window) {
    gtk_widget_hide(GTK_WIDGET(self->window));
    notify_window_visibility(self, FALSE);
  }
}
gboolean window_delete_event_cb(GtkWidget*, GdkEvent*, gpointer d) { close_or_hide_window(MY_APPLICATION(d)); return TRUE; }
gboolean window_state_event_cb(GtkWidget* w, GdkEventWindowState* e, gpointer d) {
  auto* self = MY_APPLICATION(d);
  self->maximized = (e->new_window_state & GDK_WINDOW_STATE_MAXIMIZED) != 0;
  if (e->changed_mask & GDK_WINDOW_STATE_ICONIFIED) {
    notify_window_visibility(self, (e->new_window_state & GDK_WINDOW_STATE_ICONIFIED) == 0);
  }
  gtk_widget_queue_resize(w);
  return FALSE;
}

void dynamic_tray_item_cb(GtkMenuItem* item, gpointer d) {
  auto* self = MY_APPLICATION(d);
  const auto* action = static_cast<const gchar*>(g_object_get_data(G_OBJECT(item), "still_action_id"));
  if (!action) return;
  if (g_strcmp0(action, "open_window") == 0) { show_main_window(self); return; }
  if (g_strcmp0(action, "quit") == 0) { request_quit(self); return; }
  invoke_tray_action(self, action);
}

const gchar* tray_gtk_icon_name(const gchar* icon) {
  if (!icon || !icon[0]) return nullptr;
  if (g_strcmp0(icon, "open") == 0) return "window-new-symbolic";
  if (g_strcmp0(icon, "wallpaper") == 0) return "image-x-generic-symbolic";
  if (g_strcmp0(icon, "status_active") == 0) return "media-record-symbolic";
  if (g_strcmp0(icon, "status_paused") == 0) return "radio-symbolic";
  if (g_strcmp0(icon, "next") == 0) return "media-skip-forward-symbolic";
  if (g_strcmp0(icon, "play") == 0) return "media-playback-start-symbolic";
  if (g_strcmp0(icon, "pause") == 0) return "media-playback-pause-symbolic";
  if (g_strcmp0(icon, "star_outline") == 0) return "non-starred-symbolic";
  if (g_strcmp0(icon, "star_filled") == 0) return "starred-symbolic";
  if (g_strcmp0(icon, "source_link") == 0) return "web-browser-symbolic";
  if (g_strcmp0(icon, "widgets") == 0) return "view-grid-symbolic";
  if (g_strcmp0(icon, "plugins") == 0) return "application-x-addon-symbolic";
  if (g_strcmp0(icon, "navigation") == 0) return "go-jump-symbolic";
  if (g_strcmp0(icon, "quit") == 0) return "application-exit-symbolic";
  return nullptr;
}

GtkWidget* make_tray_menu_item(const gchar* label, const gchar* icon_name, gboolean is_default) {
  if (!icon_name && !is_default) {
    return gtk_menu_item_new_with_label(label);
  }
  GtkWidget* item = gtk_menu_item_new();
  GtkWidget* box = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6);
  if (icon_name) {
    GtkWidget* img = gtk_image_new_from_icon_name(icon_name, GTK_ICON_SIZE_MENU);
    gtk_box_pack_start(GTK_BOX(box), img, FALSE, FALSE, 0);
  }
  GtkWidget* lbl = gtk_label_new(nullptr);
  if (is_default) {
    g_autofree gchar* markup = g_markup_printf_escaped("<b>%s</b>", label);
    gtk_label_set_markup(GTK_LABEL(lbl), markup);
  } else {
    gtk_label_set_text(GTK_LABEL(lbl), label);
  }
  gtk_label_set_xalign(GTK_LABEL(lbl), 0.0f);
  gtk_box_pack_start(GTK_BOX(box), lbl, TRUE, TRUE, 0);
  gtk_container_add(GTK_CONTAINER(item), box);
  return item;
}

void populate_gtk_tray_menu(MyApplication* self, GtkWidget* menu, FlValue* items) {
  if (!items || fl_value_get_type(items) != FL_VALUE_TYPE_LIST) return;
  const size_t count = fl_value_get_length(items);
  for (size_t i = 0; i < count; ++i) {
    FlValue* entry = fl_value_get_list_value(items, i);
    if (!entry || fl_value_get_type(entry) != FL_VALUE_TYPE_MAP) continue;
    FlValue* kind_v = lookup_map(entry, "kind");
    const gchar* kind = (kind_v && fl_value_get_type(kind_v) == FL_VALUE_TYPE_STRING) ? fl_value_get_string(kind_v) : "item";
    if (g_strcmp0(kind, "separator") == 0) {
      gtk_menu_shell_append(GTK_MENU_SHELL(menu), gtk_separator_menu_item_new());
      continue;
    }
    FlValue* label_v = lookup_map(entry, "label");
    FlValue* id_v = lookup_map(entry, "id");
    FlValue* icon_v = lookup_map(entry, "icon");
    FlValue* enabled_v = lookup_map(entry, "enabled");
    FlValue* checked_v = lookup_map(entry, "checked");
    FlValue* default_v = lookup_map(entry, "default");
    const gchar* label = (label_v && fl_value_get_type(label_v) == FL_VALUE_TYPE_STRING) ? fl_value_get_string(label_v) : "";
    const gchar* id = (id_v && fl_value_get_type(id_v) == FL_VALUE_TYPE_STRING) ? fl_value_get_string(id_v) : "";
    const gchar* icon = (icon_v && fl_value_get_type(icon_v) == FL_VALUE_TYPE_STRING) ? fl_value_get_string(icon_v) : "";
    const gchar* gtk_icon = tray_gtk_icon_name(icon);
    const gboolean enabled = (!enabled_v || fl_value_get_type(enabled_v) != FL_VALUE_TYPE_BOOL) ? TRUE : fl_value_get_bool(enabled_v);
    const gboolean checked = (checked_v && fl_value_get_type(checked_v) == FL_VALUE_TYPE_BOOL && fl_value_get_bool(checked_v));
    const gboolean is_default = (default_v && fl_value_get_type(default_v) == FL_VALUE_TYPE_BOOL && fl_value_get_bool(default_v));
    if (g_strcmp0(kind, "submenu") == 0) {
      FlValue* sub_items = lookup_map(entry, "items");
      if (sub_items && fl_value_get_type(sub_items) == FL_VALUE_TYPE_LIST && fl_value_get_length(sub_items) > 0) {
        GtkWidget* parent_item = make_tray_menu_item(label, gtk_icon, FALSE);
        gtk_widget_set_sensitive(parent_item, enabled);
        GtkWidget* sub_menu = gtk_menu_new();
        populate_gtk_tray_menu(self, sub_menu, sub_items);
        gtk_menu_item_set_submenu(GTK_MENU_ITEM(parent_item), sub_menu);
        gtk_menu_shell_append(GTK_MENU_SHELL(menu), parent_item);
      }
      continue;
    }
    GtkWidget* item = checked ? gtk_check_menu_item_new_with_label(label)
                              : make_tray_menu_item(label, gtk_icon, is_default);
    if (checked) gtk_check_menu_item_set_active(GTK_CHECK_MENU_ITEM(item), TRUE);
    gtk_widget_set_sensitive(item, enabled && g_strcmp0(kind, "header") != 0);
    g_object_set_data_full(G_OBJECT(item), "still_action_id", g_strdup(id), g_free);
    g_signal_connect_object(item, "activate", G_CALLBACK(dynamic_tray_item_cb), G_OBJECT(self), static_cast<GConnectFlags>(0));
    gtk_menu_shell_append(GTK_MENU_SHELL(menu), item);
  }
}

void update_status_menu_from_list(MyApplication* self, FlValue* items) {
  if (!self->status_menu) return;
  GList* children = gtk_container_get_children(GTK_CONTAINER(self->status_menu));
  for (GList* it = children; it != nullptr; it = it->next) {
    gtk_widget_destroy(GTK_WIDGET(it->data));
  }
  g_list_free(children);
  populate_gtk_tray_menu(self, self->status_menu, items);
  gtk_widget_show_all(self->status_menu);
}

void ensure_status_icon(MyApplication* self) {
  if (self->status_icon) return;
  if (gtk_icon_theme_has_icon(gtk_icon_theme_get_default(), "com.still.app-symbolic")) {
    self->status_icon = gtk_status_icon_new_from_icon_name("com.still.app-symbolic");
  } else {
    g_autofree gchar* executable = g_file_read_link("/proc/self/exe", nullptr);
    g_autofree gchar* directory = executable ? g_path_get_dirname(executable) : nullptr;
    g_autofree gchar* icon = directory ? g_build_filename(
        directory, "data", "flutter_assets", "assets", "brand", "tray.png", nullptr) : nullptr;
    self->status_icon = icon && g_file_test(icon, G_FILE_TEST_IS_REGULAR)
        ? gtk_status_icon_new_from_file(icon)
        : gtk_status_icon_new_from_icon_name("preferences-desktop-wallpaper");
  }
  gtk_status_icon_set_tooltip_text(self->status_icon, "Still");
  gtk_status_icon_set_visible(self->status_icon, TRUE);
  g_signal_connect_object(self->status_icon, "activate", G_CALLBACK(status_icon_activate_cb), G_OBJECT(self), static_cast<GConnectFlags>(0));
  g_signal_connect_object(self->status_icon, "popup-menu", G_CALLBACK(status_icon_popup_cb), G_OBJECT(self), static_cast<GConnectFlags>(0));
  self->status_menu = gtk_menu_new();
  self->chinese_ui = uses_chinese_ui();
  const bool zh = self->chinese_ui != FALSE;
  auto add = [&](const gchar* label, GCallback cb) {
    GtkWidget* item = gtk_menu_item_new_with_label(label);
    g_signal_connect_object(item, "activate", cb, G_OBJECT(self), static_cast<GConnectFlags>(0));
    gtk_menu_shell_append(GTK_MENU_SHELL(self->status_menu), item);
  };
  add(zh ? "打开 Still" : "Open Still", G_CALLBACK(status_show_cb));
  gtk_menu_shell_append(GTK_MENU_SHELL(self->status_menu), gtk_separator_menu_item_new());
  add(zh ? "下一张壁纸" : "Next Wallpaper", G_CALLBACK(status_next_cb));
  add(zh ? "播放 / 暂停轮换" : "Play / Pause Rotation", G_CALLBACK(status_toggle_cb));
  add(zh ? "收藏当前壁纸" : "Favorite Current", G_CALLBACK(status_favorite_cb));
  gtk_menu_shell_append(GTK_MENU_SHELL(self->status_menu), gtk_separator_menu_item_new());
  add(zh ? "退出 Still" : "Quit Still", G_CALLBACK(status_quit_cb));
  gtk_widget_show_all(self->status_menu);
}

FlValue* run_native_chooser_single(GtkFileChooserNative* native) {
  FlValue* value = fl_value_new_null();
  if (gtk_native_dialog_run(GTK_NATIVE_DIALOG(native)) == GTK_RESPONSE_ACCEPT) {
    g_autofree gchar* path = gtk_file_chooser_get_filename(GTK_FILE_CHOOSER(native));
    if (path) { fl_value_unref(value); value = fl_value_new_string(path); }
  }
  g_object_unref(native);
  return value;
}

FlValue* pick_image_files(GtkWindow* window) {
  const bool zh = uses_chinese_ui();
  GtkFileChooserNative* native = gtk_file_chooser_native_new(
      zh ? "导入本地图片" : "Import local images", window,
      GTK_FILE_CHOOSER_ACTION_OPEN, zh ? "导入" : "Import", zh ? "取消" : "Cancel");
  GtkFileChooser* chooser = GTK_FILE_CHOOSER(native);
  gtk_file_chooser_set_select_multiple(chooser, TRUE);
  GtkFileFilter* filter = gtk_file_filter_new();
  gtk_file_filter_set_name(filter, zh ? "图片" : "Images");
  for (const gchar* pat : {"*.jpg", "*.jpeg", "*.png", "*.webp", "*.JPG", "*.JPEG", "*.PNG", "*.WEBP"})
    gtk_file_filter_add_pattern(filter, pat);
  gtk_file_chooser_add_filter(chooser, filter);
  FlValue* paths = fl_value_new_list();
  if (gtk_native_dialog_run(GTK_NATIVE_DIALOG(native)) == GTK_RESPONSE_ACCEPT) {
    GSList* files = gtk_file_chooser_get_filenames(chooser);
    for (GSList* item = files; item; item = item->next) {
      fl_value_append_take(paths, fl_value_new_string(static_cast<gchar*>(item->data)));
      g_free(item->data);
    }
    g_slist_free(files);
  }
  g_object_unref(native);
  return paths;
}

FlValue* pick_directory(GtkWindow* window) {
  const bool zh = uses_chinese_ui();
  return run_native_chooser_single(gtk_file_chooser_native_new(
      zh ? "选择文件夹" : "Select folder", window,
      GTK_FILE_CHOOSER_ACTION_SELECT_FOLDER, zh ? "选择" : "Select", zh ? "取消" : "Cancel"));
}

bool file_options(FlValue* args, bool save, std::string* title,
                  std::string* suggested, std::vector<std::string>* extensions) {
  if (!args || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) return false;
  if (FlValue* t = fl_value_lookup_string(args, "title")) {
    if (fl_value_get_type(t) != FL_VALUE_TYPE_STRING) return false;
    *title = fl_value_get_string(t);
  }
  if (save) {
    FlValue* n = fl_value_lookup_string(args, "suggestedName");
    if (!n || fl_value_get_type(n) != FL_VALUE_TYPE_STRING) return false;
    *suggested = fl_value_get_string(n);
    if (suggested->empty() || suggested->find_first_of("/\\") != std::string::npos) return false;
  }
  if (FlValue* exts = fl_value_lookup_string(args, "extensions")) {
    if (fl_value_get_type(exts) != FL_VALUE_TYPE_LIST) return false;
    for (size_t i = 0; i < fl_value_get_length(exts); i++) {
      FlValue* v = fl_value_get_list_value(exts, i);
      if (fl_value_get_type(v) != FL_VALUE_TYPE_STRING) return false;
      const std::string ext = fl_value_get_string(v);
      if (ext.empty() || ext.find_first_not_of("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789") != std::string::npos) return false;
      extensions->push_back(ext);
    }
  }
  return true;
}

FlValue* pick_file(GtkWindow* window, bool save, const std::string& title,
                   const std::string& suggested, const std::vector<std::string>& extensions) {
  const bool zh = uses_chinese_ui();
  GtkFileChooserNative* native = gtk_file_chooser_native_new(
      title.empty() ? (save ? (zh ? "保存文件" : "Save file") : (zh ? "选择文件" : "Choose file")) : title.c_str(),
      window, save ? GTK_FILE_CHOOSER_ACTION_SAVE : GTK_FILE_CHOOSER_ACTION_OPEN,
      save ? (zh ? "保存" : "Save") : (zh ? "打开" : "Open"), zh ? "取消" : "Cancel");
  GtkFileChooser* chooser = GTK_FILE_CHOOSER(native);
  gtk_file_chooser_set_local_only(chooser, TRUE);
  if (save) { gtk_file_chooser_set_current_name(chooser, suggested.c_str()); gtk_file_chooser_set_do_overwrite_confirmation(chooser, TRUE); }
  if (!extensions.empty()) {
    GtkFileFilter* filter = gtk_file_filter_new();
    gtk_file_filter_set_name(filter, zh ? "所选文件类型" : "Selected file types");
    for (const auto& ext : extensions) gtk_file_filter_add_pattern(filter, ("*." + ext).c_str());
    gtk_file_chooser_add_filter(chooser, filter);
    GtkFileFilter* all = gtk_file_filter_new();
    gtk_file_filter_set_name(all, zh ? "所有文件" : "All files");
    gtk_file_filter_add_pattern(all, "*");
    gtk_file_chooser_add_filter(chooser, all);
  }
  return run_native_chooser_single(native);
}

std::string nm_string_prop(GDBusConnection* bus, const gchar* path, const gchar* iface, const gchar* prop) {
  g_autoptr(GVariant) reply = g_dbus_connection_call_sync(bus,
      "org.freedesktop.NetworkManager", path, "org.freedesktop.DBus.Properties", "Get",
      g_variant_new("(ss)", iface, prop), G_VARIANT_TYPE("(v)"), G_DBUS_CALL_FLAGS_NO_AUTO_START, 300, nullptr, nullptr);
  if (!reply) return "";
  g_autoptr(GVariant) inner = nullptr;
  g_variant_get(reply, "(v)", &inner);
  const gchar* s = inner ? g_variant_get_string(inner, nullptr) : nullptr;
  return s ? s : "";
}

std::string network_type() {
  g_autoptr(GDBusConnection) bus = g_bus_get_sync(G_BUS_TYPE_SYSTEM, nullptr, nullptr);
  if (bus) {
    const std::string primary = nm_string_prop(bus, "/org/freedesktop/NetworkManager", "org.freedesktop.NetworkManager", "PrimaryConnection");
    if (!primary.empty() && primary != "/") {
      const std::string t = nm_string_prop(bus, primary.c_str(), "org.freedesktop.NetworkManager.Connection.Active", "Type");
      if (t == "802-11-wireless") return "wifi";
      if (t == "802-3-ethernet" || t == "gsm" || t == "cdma") return "other";
    }
  }
  std::string primary_device, line;
  unsigned long best_metric = std::numeric_limits<unsigned long>::max();
  std::ifstream ipv4("/proc/net/route");
  while (std::getline(ipv4, line)) {
    std::istringstream row(line);
    std::string dev, dest, gw;
    unsigned long flags, refs, uses, metric;
    if (row >> dev >> dest >> gw >> std::hex >> flags >> std::dec >> refs >> uses >> metric &&
        dest == "00000000" && (flags & 1) && metric < best_metric) { primary_device = dev; best_metric = metric; }
  }
  std::ifstream ipv6("/proc/net/ipv6_route");
  while (std::getline(ipv6, line)) {
    std::istringstream row(line);
    std::string dest, prefix, src, sp, gw, dev;
    unsigned long metric, refs, uses, flags;
    if (row >> dest >> prefix >> src >> sp >> gw >> std::hex >> metric >> refs >> uses >> flags >> dev &&
        dest == std::string(32, '0') && prefix == "00" && (flags & 1) && dev != "lo" && metric < best_metric) {
      primary_device = dev; best_metric = metric;
    }
  }
  if (primary_device.empty()) return "offline";
  const std::string sysfs = "/sys/class/net/" + primary_device;
  return g_file_test((sysfs + "/wireless").c_str(), G_FILE_TEST_IS_DIR) ||
         g_file_test((sysfs + "/phy80211").c_str(), G_FILE_TEST_IS_DIR) ? "wifi" : "other";
}

void platform_method_call_cb(FlMethodChannel*, FlMethodCall* call, gpointer) {
  if (g_strcmp0(fl_method_call_get_name(call), "networkType") == 0) {
    g_autoptr(FlValue) v = fl_value_new_string(network_type().c_str());
    fl_method_call_respond_success(call, v, nullptr); return;
  }
  fl_method_call_respond_not_implemented(call, nullptr);
}

}  // namespace

static void first_frame_cb(MyApplication* self, FlView* view) {
  if (self->start_hidden) {
    gtk_widget_hide(gtk_widget_get_toplevel(GTK_WIDGET(view)));
    notify_window_visibility(self, FALSE);
    suspend_background_frames(self);
  }
}

static void window_method_call_cb(FlMethodChannel*, FlMethodCall* call, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);

  if (g_strcmp0(method, "claimDataRoot") == 0) {
    if (self->quitting) { respond_error(call, "instance_claim_failed", "Still is already shutting down"); return; }
    FlValue *root = lookup_map(args, "dataRoot"), *vals = lookup_map(args, "arguments"), *bg = lookup_map(args, "background");
    if (!root || fl_value_get_type(root) != FL_VALUE_TYPE_STRING ||
        !vals || fl_value_get_type(vals) != FL_VALUE_TYPE_LIST ||
        !bg || fl_value_get_type(bg) != FL_VALUE_TYPE_BOOL) {
      respond_error(call, "instance_claim_failed", "Expected dataRoot, launch arguments and background flag"); return;
    }
    std::vector<std::string> arguments;
    for (size_t i = 0; i < fl_value_get_length(vals); ++i) {
      FlValue* v = fl_value_get_list_value(vals, i);
      if (fl_value_get_type(v) != FL_VALUE_TYPE_STRING) { respond_error(call, "instance_claim_failed", "Expected string launch arguments"); return; }
      arguments.emplace_back(fl_value_get_string(v));
    }
    const bool hidden = fl_value_get_bool(bg);
    std::string error;
    const auto claimed = self->root_instance->Acquire(
        fl_value_get_string(root), arguments, hidden,
        [self](std::vector<std::string> cmd, bool is_bg) {
          const auto ticket = self->data_barrier->Accept();
          if (!ticket) return false;
          cmd.insert(cmd.begin(), "--");
          PendingExternalCommand pending{ticket, std::move(cmd)};
          if (self->application_ready) forward_external_command(self, std::move(pending));
          else self->pending_commands->push_back(std::move(pending));
          if (!is_bg) show_main_window(self);
          return true;
        }, &error);
    if (claimed == RootInstance::Claim::failed) { respond_error(call, "instance_claim_failed", error.c_str()); return; }
    if (claimed == RootInstance::Claim::owner) {
      self->owns_data_root = TRUE;
      ensure_status_icon(self);
      if (!hidden) show_main_window(self);
      else notify_window_visibility(self, FALSE);
    }
    g_autoptr(FlValue) owner = fl_value_new_bool(claimed == RootInstance::Claim::owner);
    fl_method_call_respond_success(call, owner, nullptr); return;
  } else if (g_strcmp0(method, "applicationReady") == 0) {
    self->application_ready = TRUE; self->data_barrier->ApplicationReady();
    auto pending = std::move(*self->pending_commands); self->pending_commands->clear();
    for (auto& cmd : pending) forward_external_command(self, std::move(cmd));
    suspend_background_frames(self);
  } else if (g_strcmp0(method, "setDataMaintenance") == 0) { set_data_maintenance(self, call); return;
  } else if (g_strcmp0(method, "minimize") == 0) { gtk_window_iconify(self->window);
  } else if (g_strcmp0(method, "toggleMaximize") == 0) {
    if (self->maximized || gtk_window_is_maximized(self->window)) gtk_window_unmaximize(self->window); else gtk_window_maximize(self->window);
  } else if (g_strcmp0(method, "close") == 0) { close_or_hide_window(self);
  } else if (g_strcmp0(method, "quit") == 0) { request_quit(self);
  } else if (g_strcmp0(method, "show") == 0) { show_main_window(self);
  } else if (g_strcmp0(method, "setLocale") == 0) {
    self->chinese_ui = args && fl_value_get_type(args) == FL_VALUE_TYPE_STRING ? g_str_has_prefix(fl_value_get_string(args), "zh") : uses_chinese_ui();
  } else if (g_strcmp0(method, "updateTrayTooltip") == 0) {
    if (!args || fl_value_get_type(args) != FL_VALUE_TYPE_STRING) { respond_error(call, "invalid_tooltip", "Expected a tooltip string"); return; }
    const gchar* tip = fl_value_get_string(args);
    if (self->status_icon) gtk_status_icon_set_tooltip_text(self->status_icon, (tip && tip[0]) ? tip : "Still");
  } else if (g_strcmp0(method, "updateTrayMenu") == 0) {
    if (!args || fl_value_get_type(args) != FL_VALUE_TYPE_LIST) { respond_error(call, "invalid_tray_menu", "Expected a tray menu list"); return; }
    update_status_menu_from_list(self, args);
  } else if (g_strcmp0(method, "trimWorkingSet") == 0) {
    // No-op on Linux.
  } else if (g_strcmp0(method, "isLaunchAtStartupEnabled") == 0) {
    FlValue* root = lookup_map(args, "dataRoot");
    if (!root || fl_value_get_type(root) != FL_VALUE_TYPE_STRING || !g_path_is_absolute(fl_value_get_string(root))) {
      respond_error(call, "invalid_startup_value", "Expected an absolute dataRoot"); return;
    }
    g_autoptr(GError) error = nullptr;
    g_autoptr(FlValue) enabled = fl_value_new_bool(launch_at_startup_enabled(fl_value_get_string(root), &error));
    if (error) { respond_error(call, "startup_update_failed", error->message); return; }
    fl_method_call_respond_success(call, enabled, nullptr); return;
  } else if (g_strcmp0(method, "setLaunchAtStartupEnabled") == 0) {
    FlValue *root = lookup_map(args, "dataRoot"), *enabled = lookup_map(args, "enabled");
    if (!root || fl_value_get_type(root) != FL_VALUE_TYPE_STRING || !g_path_is_absolute(fl_value_get_string(root)) ||
        !enabled || fl_value_get_type(enabled) != FL_VALUE_TYPE_BOOL) {
      respond_error(call, "invalid_startup_value", "Expected enabled and an absolute dataRoot"); return;
    }
    g_autoptr(GError) error = nullptr;
    if (!set_launch_at_startup(fl_value_get_bool(enabled), fl_value_get_string(root), &error)) { respond_error(call, "startup_update_failed", error->message); return; }
  } else if (g_strcmp0(method, "startDrag") == 0) {
    GdkDisplay* disp = self->window ? gtk_widget_get_display(GTK_WIDGET(self->window)) : nullptr;
    GdkDevice* ptr = disp && gdk_display_get_default_seat(disp) ? gdk_seat_get_pointer(gdk_display_get_default_seat(disp)) : nullptr;
    if (ptr) { gint px = 0, py = 0; gdk_device_get_position(ptr, nullptr, &px, &py); gtk_window_begin_move_drag(self->window, GDK_BUTTON_PRIMARY, px, py, GDK_CURRENT_TIME); }
  } else if (g_strcmp0(method, "pickImages") == 0) {
    g_autoptr(FlValue) paths = pick_image_files(self->window); fl_method_call_respond_success(call, paths, nullptr); return;
  } else if (g_strcmp0(method, "pickDirectory") == 0) {
    g_autoptr(FlValue) path = pick_directory(self->window); fl_method_call_respond_success(call, path, nullptr); return;
  } else if (g_strcmp0(method, "pickFile") == 0 || g_strcmp0(method, "saveFile") == 0) {
    const bool save = g_strcmp0(method, "saveFile") == 0;
    std::string title, suggested; std::vector<std::string> extensions;
    if (!file_options(args, save, &title, &suggested, &extensions)) { respond_error(call, "invalid_file_options", "Expected a filename and extensions without dots"); return; }
    g_autoptr(FlValue) path = pick_file(self->window, save, title, suggested, extensions);
    fl_method_call_respond_success(call, path, nullptr); return;
  } else if (g_strcmp0(method, "openExternal") == 0) {
    if (!args || fl_value_get_type(args) != FL_VALUE_TYPE_STRING) { respond_error(call, "invalid_uri", "Expected a source URI string"); return; }
    g_autoptr(GError) error = nullptr;
    if (!gtk_show_uri_on_window(self->window, fl_value_get_string(args), GDK_CURRENT_TIME, &error)) { respond_error(call, "open_failed", error->message); return; }
    g_autoptr(FlValue) opened = fl_value_new_bool(TRUE); fl_method_call_respond_success(call, opened, nullptr); return;
  } else { fl_method_call_respond_not_implemented(call, nullptr); return; }
  fl_method_call_respond_success(call, nullptr, nullptr);
}

static void drag_data_received_cb(GtkWidget*, GdkDragContext* context, gint, gint,
    GtkSelectionData* data, guint, guint time, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  gboolean accepted = FALSE;
  g_auto(GStrv) uris = gtk_selection_data_get_uris(data);
  if (uris && self->data_barrier) {
    std::vector<std::string> arguments;
    arguments.emplace_back("--");
    for (gchar** u = uris; *u && arguments.size() <= 1024; ++u) {
      g_autofree gchar* path = g_filename_from_uri(*u, nullptr, nullptr);
      if (path && path[0] != '\0') arguments.emplace_back(path);
    }
    if (arguments.size() > 1) {
      if (const auto ticket = self->data_barrier->Accept()) {
        PendingExternalCommand pending{ticket, std::move(arguments)};
        if (self->application_ready) forward_external_command(self, std::move(pending));
        else self->pending_commands->push_back(std::move(pending));
        accepted = TRUE;
      }
    }
  }
  gtk_drag_finish(context, accepted, FALSE, time);
}

static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  if (self->window) { show_main_window(self); return; }
  GtkWindow* window = GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  self->window = window;
  g_object_add_weak_pointer(G_OBJECT(window), reinterpret_cast<gpointer*>(&self->window));
  gtk_window_set_title(window, "Still");
  // GTK 3 otherwise announces server decorations on KDE Wayland even when decorated is false.
  gtk_window_set_titlebar(window, gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0));
  gtk_window_set_decorated(window, FALSE); gtk_window_set_resizable(window, TRUE); gtk_window_set_default_size(window, 1120, 680);
  g_signal_connect_object(window, "delete-event", G_CALLBACK(window_delete_event_cb), G_OBJECT(self), static_cast<GConnectFlags>(0));
  g_signal_connect_object(window, "window-state-event", G_CALLBACK(window_state_event_cb), G_OBJECT(self), static_cast<GConnectFlags>(0));
  static GtkTargetEntry drop_targets[] = {{const_cast<gchar*>("text/uri-list"), 0, 0}};
  gtk_drag_dest_set(GTK_WIDGET(window), GTK_DEST_DEFAULT_ALL, drop_targets, 1, GDK_ACTION_COPY);
  g_signal_connect_object(window, "drag-data-received", G_CALLBACK(drag_data_received_cb), G_OBJECT(self), static_cast<GConnectFlags>(0));
  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(project, self->dart_entrypoint_arguments);
  FlView* view = fl_view_new(project);
  GdkRGBA bg; gdk_rgba_parse(&bg, "#000000"); fl_view_set_background_color(view, &bg);
  gtk_widget_show(GTK_WIDGET(view)); gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));
  FlBinaryMessenger* messenger = fl_engine_get_binary_messenger(fl_view_get_engine(view));
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->window_channel = fl_method_channel_new(messenger, "com.still.app/window", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->window_channel, window_method_call_cb, self, nullptr);
  GdkDisplay* system_display = gtk_widget_get_display(GTK_WIDGET(window));
  g_signal_connect_object(gdk_display_get_default_screen(system_display), "monitors-changed", G_CALLBACK(monitor_changed_cb), G_OBJECT(self), static_cast<GConnectFlags>(0));
  g_autoptr(GError) bus_error = nullptr;
  self->system_bus = g_bus_get_sync(G_BUS_TYPE_SYSTEM, nullptr, &bus_error);
  if (self->system_bus) {
    self->sleep_subscription = g_dbus_connection_signal_subscribe(
        self->system_bus, "org.freedesktop.login1", "org.freedesktop.login1.Manager", "PrepareForSleep",
        "/org/freedesktop/login1", nullptr, G_DBUS_SIGNAL_FLAGS_NONE, prepare_for_sleep_cb, self, nullptr);
  } else { g_warning("System wake events are unavailable: %s", bus_error->message); }
  self->platform_channel = fl_method_channel_new(messenger, "com.still.app/platform", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->platform_channel, platform_method_call_cb, self, nullptr);
  self->desktop_widgets = new DesktopWidgetHost(messenger, system_display);
  g_signal_connect_object(view, "first-frame", G_CALLBACK(first_frame_cb), G_OBJECT(self), G_CONNECT_SWAPPED);
  gtk_widget_realize(GTK_WIDGET(view)); fl_register_plugins(FL_PLUGIN_REGISTRY(view)); gtk_widget_grab_focus(GTK_WIDGET(view));
}

static int my_application_command_line(GApplication* application, GApplicationCommandLine* command_line) {
  MyApplication* self = MY_APPLICATION(application);
  int count = 0; g_auto(GStrv) arguments = g_application_command_line_get_arguments(command_line, &count); (void)count;
  if (!self->window) {
    g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
    self->dart_entrypoint_arguments = g_strdupv(arguments + 1); self->start_hidden = TRUE;
    g_application_activate(application);
  } else { show_main_window(self); }
  return 0;
}

static void my_application_startup(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
  GActionEntry quit_action{}; quit_action.name = "quit";
  quit_action.activate = [](GSimpleAction*, GVariant*, gpointer d) { request_quit(MY_APPLICATION(d)); };
  g_action_map_add_action_entries(G_ACTION_MAP(application), &quit_action, 1, application);
  const gchar* accels[] = {"<Primary>q", nullptr};
  gtk_application_set_accels_for_action(GTK_APPLICATION(application), "app.quit", accels);
}

static void my_application_shutdown(GApplication* application) { G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application); }

static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  if (self->quit_error_dialog) {
    g_object_remove_weak_pointer(G_OBJECT(self->quit_error_dialog), reinterpret_cast<gpointer*>(&self->quit_error_dialog));
    gtk_widget_destroy(self->quit_error_dialog); self->quit_error_dialog = nullptr;
  }
  if (self->root_instance) self->root_instance->StopAccepting();
  if (self->data_barrier) self->data_barrier->Stop();
  if (self->data_maintenance_timeout) { g_source_remove(self->data_maintenance_timeout); self->data_maintenance_timeout = 0; }
  if (self->external_command_cancellable) g_cancellable_cancel(self->external_command_cancellable);
  g_clear_object(&self->external_command_cancellable); detach_method_handlers(self);
  if (self->window) g_object_remove_weak_pointer(G_OBJECT(self->window), reinterpret_cast<gpointer*>(&self->window));
  g_clear_object(&self->window_channel); g_clear_object(&self->platform_channel);
  if (self->system_bus && self->sleep_subscription) { g_dbus_connection_signal_unsubscribe(self->system_bus, self->sleep_subscription); self->sleep_subscription = 0; }
  g_clear_object(&self->system_bus);
  if (self->status_icon) { g_signal_handlers_disconnect_by_data(self->status_icon, self); gtk_status_icon_set_visible(self->status_icon, FALSE); g_clear_object(&self->status_icon); }
  if (self->status_menu) { gtk_widget_destroy(self->status_menu); self->status_menu = self->status_show_item = self->status_next_item = self->status_toggle_item = self->status_favorite_item = self->status_quit_item = nullptr; }
  self->window = nullptr; g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}
static void my_application_finalize(GObject* object) {
  MyApplication* self = MY_APPLICATION(object); destroy_desktop_widgets(self);
  delete self->root_instance; self->root_instance = nullptr;
  delete self->pending_commands; self->pending_commands = nullptr;
  delete self->data_barrier; self->data_barrier = nullptr;
  G_OBJECT_CLASS(my_application_parent_class)->finalize(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->command_line = my_application_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
  G_OBJECT_CLASS(klass)->finalize = my_application_finalize;
}

static void my_application_init(MyApplication* self) {
  self->root_instance = new RootInstance(); self->pending_commands = new std::vector<PendingExternalCommand>();
  self->data_barrier = new DataMaintenanceBarrier(); self->external_command_cancellable = g_cancellable_new();
}

MyApplication* my_application_new() {
  g_set_prgname(APPLICATION_ID);
  return MY_APPLICATION(g_object_new(my_application_get_type(), "application-id", APPLICATION_ID, "flags",
      static_cast<GApplicationFlags>(G_APPLICATION_HANDLES_COMMAND_LINE | G_APPLICATION_NON_UNIQUE), nullptr));
}

#if defined(__GNUC__)
#pragma GCC diagnostic pop
#endif
