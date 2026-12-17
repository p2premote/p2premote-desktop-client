#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#include <libayatana-appindicator/app-indicator.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  AppIndicator* indicator;
  FlMethodChannel* window_channel;
  GtkWindow* main_window;
  GtkWidget* open_item;
  GtkWidget* logout_item;
  GtkWidget* close_ui_item;
  GtkWidget* quit_all_item;
  gboolean english;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static void update_tray_labels(MyApplication* self) {
  if (self->open_item != nullptr) {
    gtk_menu_item_set_label(GTK_MENU_ITEM(self->open_item),
                            self->english ? "Open p2pRemote" : "打开 p2pRemote");
  }
  if (self->logout_item != nullptr) {
    gtk_menu_item_set_label(GTK_MENU_ITEM(self->logout_item),
                            self->english ? "Sign out" : "退出登录");
  }
  if (self->close_ui_item != nullptr) {
    gtk_menu_item_set_label(GTK_MENU_ITEM(self->close_ui_item),
                            self->english ? "Close UI" : "关闭 UI");
  }
  if (self->quit_all_item != nullptr) {
    gtk_menu_item_set_label(GTK_MENU_ITEM(self->quit_all_item),
                            self->english ? "Quit completely" : "完全关闭");
  }
}

static void show_client(GtkMenuItem*, gpointer data) {
  GtkWindow* window = GTK_WINDOW(data);
  gtk_widget_show(GTK_WIDGET(window));
  gtk_window_present(window);
}

static void dispatch_tray_action(MyApplication* self, const gchar* action) {
  gboolean was_hidden =
      self->main_window != nullptr &&
      !gtk_widget_get_visible(GTK_WIDGET(self->main_window));
  if (self->main_window != nullptr) {
    gtk_widget_show(GTK_WIDGET(self->main_window));
    gtk_window_present(self->main_window);
  }
  if (self->window_channel != nullptr) {
    g_autoptr(FlValue) args = fl_value_new_map();
    fl_value_set_string_take(args, "action", fl_value_new_string(action));
    fl_value_set_string_take(args, "was_hidden", fl_value_new_bool(was_hidden));
    fl_method_channel_invoke_method(self->window_channel, "TrayAction",
                                   args, nullptr, nullptr, nullptr);
  }
}

static void request_logout(GtkMenuItem*, gpointer data) {
  dispatch_tray_action(MY_APPLICATION(data), "logout");
}

static void request_close_ui(GtkMenuItem*, gpointer data) {
  dispatch_tray_action(MY_APPLICATION(data), "close_ui");
}

static void request_quit_all(GtkMenuItem*, gpointer data) {
  dispatch_tray_action(MY_APPLICATION(data), "quit_all");
}

static gboolean hide_client(GtkWidget* window, GdkEvent*, gpointer) {
  gtk_widget_hide(window);
  return TRUE;
}

static void open_approvals(GSimpleAction*, GVariant*, gpointer data) {
  MyApplication* self = MY_APPLICATION(data);
  g_application_activate(G_APPLICATION(self));
  if (self->window_channel != nullptr) {
    fl_method_channel_invoke_method(self->window_channel, "OpenApprovals",
                                   nullptr, nullptr, nullptr, nullptr);
  }
}

static void window_method_call(FlMethodChannel*, FlMethodCall* call,
                               gpointer data) {
  MyApplication* self = MY_APPLICATION(data);
  const gchar* method = fl_method_call_get_name(call);
  FlValue* arguments = fl_method_call_get_args(call);
  if (g_strcmp0(method, "SetWindowLocale") == 0) {
    if (arguments != nullptr &&
        fl_value_get_type(arguments) == FL_VALUE_TYPE_STRING) {
      const gchar* locale = fl_value_get_string(arguments);
      self->english = locale != nullptr && g_str_has_prefix(locale, "en");
      update_tray_labels(self);
    }
    fl_method_call_respond_success(call, nullptr, nullptr);
    return;
  }
  if (g_strcmp0(method, "QuitInterface") == 0) {
    fl_method_call_respond_success(call, nullptr, nullptr);
    g_application_quit(G_APPLICATION(self));
    return;
  }
  if (g_strcmp0(method, "HideWindow") == 0) {
    if (self->main_window != nullptr) {
      gtk_widget_hide(GTK_WIDGET(self->main_window));
    }
    fl_method_call_respond_success(call, nullptr, nullptr);
    return;
  }
  if (g_strcmp0(method, "NotifyApproval") != 0 ||
      arguments == nullptr || fl_value_get_type(arguments) != FL_VALUE_TYPE_STRING) {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  g_autoptr(GNotification) notification = g_notification_new("p2pRemote");
  g_notification_set_body(notification, fl_value_get_string(arguments));
  g_notification_set_default_action(notification, "app.open-approvals");
  g_notification_add_button(notification, "p2pRemote", "app.open-approvals");
  g_application_send_notification(G_APPLICATION(self), "connection-request",
                                  notification);
  g_autoptr(FlValue) result = fl_value_new_bool(TRUE);
  fl_method_call_respond_success(call, result, nullptr);
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  GList* windows = gtk_application_get_windows(GTK_APPLICATION(application));
  if (windows) {
    gtk_widget_show(GTK_WIDGET(windows->data));
    gtk_window_present(GTK_WINDOW(windows->data));
    return;
  }
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  self->main_window = window;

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
    gtk_header_bar_set_title(header_bar, "p2pRemote");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "p2pRemote");
  }

  // 初始内容区 1000×700，最小 960×600。
  gtk_window_set_default_size(window, 1000, 700);
  GdkGeometry geometry;
  geometry.min_width = 960;
  geometry.min_height = 600;
  gtk_window_set_geometry_hints(GTK_WINDOW(window), nullptr, &geometry,
                                GDK_HINT_MIN_SIZE);
  g_signal_connect(window, "delete-event", G_CALLBACK(hide_client), nullptr);
  gtk_widget_show(GTK_WIDGET(window));

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->window_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "top.p2premote/window", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->window_channel,
                                            window_method_call, self, nullptr);

  gtk_widget_grab_focus(GTK_WIDGET(view));
  g_autofree gchar* executable = g_file_read_link("/proc/self/exe", nullptr);
  g_autofree gchar* executable_dir = g_path_get_dirname(executable);
  g_autofree gchar* tray_icon = g_build_filename(
      executable_dir, "data", "tray_icon.png", nullptr);
  const gchar* indicator_icon =
      gtk_icon_theme_has_icon(gtk_icon_theme_get_default(), "p2premote")
          ? "p2premote" : tray_icon;
  self->indicator = APP_INDICATOR(g_object_new(
      APP_INDICATOR_TYPE, "id", "p2premote", "icon-name", indicator_icon,
      "category", "ApplicationStatus", nullptr));
  app_indicator_set_title(self->indicator, "p2pRemote");
  GtkWidget* menu = gtk_menu_new();
  self->open_item = gtk_menu_item_new_with_label("打开 p2pRemote");
  g_signal_connect(self->open_item, "activate", G_CALLBACK(show_client), window);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), self->open_item);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), gtk_separator_menu_item_new());
  self->logout_item = gtk_menu_item_new_with_label("退出登录");
  g_signal_connect(self->logout_item, "activate", G_CALLBACK(request_logout), self);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), self->logout_item);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), gtk_separator_menu_item_new());
  self->close_ui_item = gtk_menu_item_new_with_label("关闭 UI");
  g_signal_connect(self->close_ui_item, "activate", G_CALLBACK(request_close_ui), self);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), self->close_ui_item);
  self->quit_all_item = gtk_menu_item_new_with_label("完全关闭");
  g_signal_connect(self->quit_all_item, "activate", G_CALLBACK(request_quit_all), self);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), self->quit_all_item);
  update_tray_labels(self);
  gtk_widget_show_all(menu);
  app_indicator_set_menu(self->indicator, GTK_MENU(menu));
  app_indicator_set_status(self->indicator, APP_INDICATOR_STATUS_ACTIVE);
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application, gchar*** arguments, int* exit_status) {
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
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
  g_autoptr(GSimpleAction) action = g_simple_action_new("open-approvals", nullptr);
  g_signal_connect(action, "activate", G_CALLBACK(open_approvals), application);
  g_action_map_add_action(G_ACTION_MAP(application), G_ACTION(action));
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  g_application_withdraw_notification(application, "connection-request");
  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_object(&self->indicator);
  g_clear_object(&self->window_channel);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line = my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID,
                                     nullptr));
}
