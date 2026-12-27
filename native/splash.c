/* ahl_splash STATUS VERSION [ICON]: AHL's splash screen while the world starts (broker/ahl). Shows icon, name, version, the phase and its step, which the file STATUS, open as its standard input, tells (one line each, in order):
     start                the world starts: its broker
     services I N NAME    the world's step I of N (ahl.SystemServices)
     app                  the world serves (ahl)
     app LABEL            the app LABEL starts (ahl.Splash)
     appstep I N NAME     its step I of N (task, sandbox, process)
     done                 the app's first window is there (ahl.DesktopTasks): the splash ends
     error TEXT           the start failed: TEXT with a button to close
   The bar is the share of the phase's steps done. Without ICON the logo is drawn from the icon's shapes (splash-logo.h) and moves: waves at the antennas' balls, a slight sway, now and then a blink, at most 20 frames a second, only its area; it stands still when the desktop switched animations off and when the start failed. With ICON (an app's) that file stands still. Ends with its parent (ahl). GTK 3, on Wayland natively. */
#include <gtk/gtk.h>
#include <inttypes.h>
#include <math.h>
#include <signal.h>
#include <string.h>
#include <sys/prctl.h>
#include <unistd.h>
#include "splash-logo.h"

enum { T_START, T_STARTING, T_APP, T_FAILED, T_CLOSE, T_VERSION, T_COUNT };

static const struct { const char* lang; const char* t[T_COUNT]; } texts[] = {
    {"en", {"Starting AHL …", "Starting %s …", "Opening the app …", "AHL could not start", "Close", "Version %s"}},
    {"cs", {"Spouští se AHL …", "Spouští se %s …", "Otevírá se aplikace …", "AHL se nepodařilo spustit", "Zavřít", "Verze %s"}},
    {"de", {"AHL wird gestartet …", "%s wird gestartet …", "App wird geöffnet …", "AHL konnte nicht starten", "Schliessen", "Version %s"}},
    {"es", {"Iniciando AHL …", "Iniciando %s …", "Abriendo la aplicación …", "No se pudo iniciar AHL", "Cerrar", "Versión %s"}},
    {"fr", {"Démarrage d'AHL …", "Démarrage de %s …", "Ouverture de l'application …", "AHL n'a pas pu démarrer", "Fermer", "Version %s"}},
    {"it", {"Avvio di AHL …", "Avvio di %s …", "Apertura dell'app …", "Impossibile avviare AHL", "Chiudi", "Versione %s"}},
    {"ja", {"AHL を起動しています…", "%s を起動しています…", "アプリを開いています…", "AHL を起動できませんでした", "閉じる", "バージョン %s"}},
    {"nl", {"AHL wordt gestart …", "%s wordt gestart …", "App wordt geopend …", "AHL kon niet starten", "Sluiten", "Versie %s"}},
    {"pl", {"Uruchamianie AHL …", "Uruchamianie: %s …", "Otwieranie aplikacji …", "Nie udało się uruchomić AHL", "Zamknij", "Wersja %s"}},
    {"pt", {"Iniciando o AHL …", "Iniciando %s …", "Abrindo o app …", "Não foi possível iniciar o AHL", "Fechar", "Versão %s"}},
    {"ru", {"Запуск AHL …", "Запуск %s …", "Открытие приложения …", "Не удалось запустить AHL", "Закрыть", "Версия %s"}},
    {"uk", {"Запуск AHL …", "Запуск %s …", "Відкриття застосунку …", "Не вдалося запустити AHL", "Закрити", "Версія %s"}},
    {"zh", {"正在启动 AHL…", "正在启动 %s…", "正在打开应用…", "无法启动 AHL", "关闭", "版本 %s"}},
};

/* the desktop's language as the camera helper takes it (native/camera.c) */
static size_t desktop_language(void) {
    const char* l = getenv("LC_ALL");
    if (l == NULL || *l == 0) l = getenv("LC_MESSAGES");
    if (l == NULL || *l == 0) l = getenv("LANG");
    if (l == NULL || *l == 0 || strcmp(l, "C") == 0 || strncmp(l, "C.", 2) == 0 || strcmp(l, "POSIX") == 0) return 0;
    const char* list = getenv("LANGUAGE");
    if (list != NULL && *list != 0) l = list;
    for (size_t i = 1; i < G_N_ELEMENTS(texts); i++) {
        const size_t n = strlen(texts[i].lang);
        if (strncmp(l, texts[i].lang, n) == 0 && (l[n] == 0 || l[n] == '_' || l[n] == '.' || l[n] == '@' || l[n] == ':')) {
            if (strcmp(texts[i].lang, "zh") == 0 && strncmp(l, "zh_CN", 5) != 0 && strncmp(l, "zh_SG", 5) != 0 && l[2] != 0 && l[2] != ':') return 0;
            return i;
        }
    }
    return 0;
}

static const char* const* t;
static GtkWidget *phase, *step, *bar, *detail, *close_button;
static gsize seen;           /* the status's bytes read */
static gint64 changed_at;    /* monotonic µs of the last change */
static gboolean failed, app; /* the app's phase begun */

static void stop_moving(void);
static void show_step(uint32_t i, uint32_t n, const char* name) {
    if (n == 0 || i == 0) return;
    const gdouble f = (gdouble)(i - 1) / n;
    if (f >= gtk_progress_bar_get_fraction(GTK_PROGRESS_BAR(bar))) {
        gtk_progress_bar_set_fraction(GTK_PROGRESS_BAR(bar), f);
        gtk_label_set_text(GTK_LABEL(step), name);
    }
}

static gboolean status(const char* line) {
    uint32_t i = 0, n = 0;
    int at = 0;
    if (strcmp(line, "done") == 0) return FALSE;
    if (strncmp(line, "error ", 6) == 0) {
        failed = TRUE;
        stop_moving();
        gtk_label_set_text(GTK_LABEL(phase), t[T_FAILED]);
        gtk_label_set_text(GTK_LABEL(detail), line + 6);
        gtk_widget_hide(bar);
        gtk_widget_hide(step);
        gtk_widget_show(detail);
        gtk_widget_show(close_button);
    } else if (strcmp(line, "start") == 0) {
        show_step(1, 1, "broker");
    } else if (sscanf(line, "services %" SCNu32 " %" SCNu32 " %n", &i, &n, &at) == 2 && at > 0 && !app) {
        show_step(i, n, line + at);
    } else if (strcmp(line, "app") == 0 && !app) {   /* the world serves: its steps done */
        gtk_label_set_text(GTK_LABEL(phase), t[T_APP]);
        gtk_label_set_text(GTK_LABEL(step), "");
        gtk_progress_bar_set_fraction(GTK_PROGRESS_BAR(bar), 1);
    } else if (strncmp(line, "app ", 4) == 0) {
        app = TRUE;
        gchar* p = g_strdup_printf(t[T_STARTING], line + 4);
        gtk_label_set_text(GTK_LABEL(phase), p);
        g_free(p);
        gtk_progress_bar_set_fraction(GTK_PROGRESS_BAR(bar), 0);
    } else if (sscanf(line, "appstep %" SCNu32 " %" SCNu32 " %n", &i, &n, &at) == 2 && at > 0 && app) {
        show_step(i, n, line + at);
    }
    return TRUE;
}

static gboolean poll_status(gpointer data) {
    (void)data;
    const gint64 now = g_get_monotonic_time();
    gchar* text = NULL;
    gsize len = 0;
    if (!failed && g_file_get_contents("/proc/self/fd/0", &text, &len, NULL) && len > seen) {
        changed_at = now;
        gchar* end = strrchr(text, '\n');   /* whole lines only */
        if (end != NULL && (gsize)(end - text) >= seen) {
            *end = 0;
            gchar** lines = g_strsplit(text + seen, "\n", -1);
            seen = (gsize)(end - text) + 1;
            for (gchar** l = lines; *l != NULL; l++) {
                if (**l != 0 && !status(*l)) { g_strfreev(lines); g_free(text); gtk_main_quit(); return G_SOURCE_REMOVE; }
                if (failed) break;
            }
            g_strfreev(lines);
        }
    }
    g_free(text);
    /* nothing new for 10 minutes (an error shown: 1 minute): not left on the screen */
    if (now - changed_at > (failed ? 60 : 600) * G_USEC_PER_SEC) { gtk_main_quit(); return G_SOURCE_REMOVE; }
    return G_SOURCE_CONTINUE;
}

/* The icon is drawn beside the window, not before it: gdk-pixbuf's loader (glycin) starts a sandbox for it, in a Flatpak through the portal (100 ms) */
static GtkWidget* image;
static gboolean show_icon(gpointer pixbuf) {
    gtk_image_set_from_pixbuf(GTK_IMAGE(image), pixbuf);
    g_object_unref(pixbuf);
    return G_SOURCE_REMOVE;
}
static gpointer load_icon(gpointer file) {
    GdkPixbuf* pixbuf = gdk_pixbuf_new_from_file_at_size(file, 128, 128, NULL);
    if (pixbuf != NULL) g_idle_add(show_icon, pixbuf);
    return NULL;
}

/* The logo: drawn from the icon's shapes; LOOP_MS one round of the motion (waves twice, sway twice, one blink) */
enum { LOOP_MS = 3000, FRAME_MS = 50, BLINK_AT = 42, BLINK_LEN = 3 };   /* BLINK_*: per cent of the round */
static GtkWidget* logo;
static gboolean moving;
static gint64 began;

static void shape(cairo_t* c, const double* p, size_t n) {
    cairo_new_sub_path(c);
    for (size_t i = 0; i < n;) {
        switch ((uint8_t)p[i]) {
        case 0: cairo_move_to(c, p[i + 1], p[i + 2]); i += 3; break;
        case 1: cairo_line_to(c, p[i + 1], p[i + 2]); i += 3; break;
        case 2: cairo_curve_to(c, p[i + 1], p[i + 2], p[i + 3], p[i + 4], p[i + 5], p[i + 6]); i += 7; break;
        default: cairo_close_path(c); i += 1; break;
        }
    }
}
#define SHAPE(c, a) shape(c, a, G_N_ELEMENTS(a))

static void hex(const char* h, double* r, double* g, double* b) {
    uint32_t v = 0;
    sscanf(h, "%" SCNx32, &v);
    *r = ((v >> 16) & 255) / 255.0; *g = ((v >> 8) & 255) / 255.0; *b = (v & 255) / 255.0;
}
static cairo_pattern_t* gradient(double y0, double y1, const char* from, const char* to) {
    cairo_pattern_t* g = cairo_pattern_create_linear(0, y0, 0, y1);
    double r, gr, b;
    hex(from, &r, &gr, &b); cairo_pattern_add_color_stop_rgb(g, 0, r, gr, b);
    hex(to, &r, &gr, &b); cairo_pattern_add_color_stop_rgb(g, 1, r, gr, b);
    return g;
}

static void wave(cairo_t* c, double x, double from, double to, double phase) {
    double r, g, b;
    hex(LOGO_WAVE_COLOR, &r, &g, &b);
    for (uint8_t k = 0; k < 2; k++) {
        const double p = fmod(phase * 2 + k * 0.5, 1), radius = LOGO_WAVE_R + p * LOGO_WAVE_SPAN;
        cairo_set_source_rgba(c, r, g, b, (1 - p) * 0.75);
        cairo_new_path(c);
        cairo_arc(c, x, LOGO_WAVE_Y, radius, from * G_PI / 180, to * G_PI / 180);
        cairo_stroke(c);
    }
}

static void antenna(cairo_t* c, double px, double py, double deg, const double* a, size_t na, const double* ball, size_t nb, cairo_pattern_t* green) {
    cairo_save(c);
    cairo_translate(c, px, py); cairo_rotate(c, deg * G_PI / 180); cairo_translate(c, -px, -py);
    cairo_set_source(c, green);
    shape(c, a, na); shape(c, ball, nb);
    cairo_fill(c);
    cairo_restore(c);
}

static gboolean draw_logo(GtkWidget* w, cairo_t* c, gpointer data) {
    (void)data;
    /* standing still: a pose between the motion's steps (waves out, eyes open) */
    const double phase = moving ? (double)((g_get_monotonic_time() - began) / 1000 % LOOP_MS) / LOOP_MS : 0.13;
    const double sway = moving ? LOGO_SWAY * sin(2 * G_PI * phase * 2) : 0;
    double blink = 1, d = fabs(phase - BLINK_AT / 100.0);
    if (moving && d < BLINK_LEN / 100.0) blink = fmax(0.08, d / (BLINK_LEN / 100.0));
    const double size = fmin(gtk_widget_get_allocated_width(w), gtk_widget_get_allocated_height(w));
    cairo_translate(c, (gtk_widget_get_allocated_width(w) - size) / 2, (gtk_widget_get_allocated_height(w) - size) / 2);
    cairo_scale(c, size / LOGO_VIEW, size / LOGO_VIEW);
    cairo_translate(c, -LOGO_VIEW_X, -LOGO_VIEW_Y);
    cairo_pattern_t* green = gradient(90, 430, LOGO_GREEN_FROM, LOGO_GREEN_TO);
    cairo_pattern_t* orange = gradient(296, 392, LOGO_ORANGE_FROM, LOGO_ORANGE_TO);
    cairo_set_line_width(c, LOGO_WAVE_WIDTH); cairo_set_line_cap(c, CAIRO_LINE_CAP_ROUND);
    wave(c, LOGO_WAVE_L_X, LOGO_WAVE_L_FROM, LOGO_WAVE_L_TO, phase);
    wave(c, LOGO_WAVE_R_X, LOGO_WAVE_R_FROM, LOGO_WAVE_R_TO, phase);
    antenna(c, LOGO_PIVOT_L_X, LOGO_PIVOT_L_Y, sway, LOGO_ANT_L, G_N_ELEMENTS(LOGO_ANT_L), LOGO_BALL_L, G_N_ELEMENTS(LOGO_BALL_L), green);
    antenna(c, LOGO_PIVOT_R_X, LOGO_PIVOT_R_Y, -sway, LOGO_ANT_R, G_N_ELEMENTS(LOGO_ANT_R), LOGO_BALL_R, G_N_ELEMENTS(LOGO_BALL_R), green);
    cairo_set_source(c, green); SHAPE(c, LOGO_HEAD); cairo_fill(c);
    cairo_set_source_rgb(c, 1, 1, 1); SHAPE(c, LOGO_MASK); cairo_fill(c);
    cairo_save(c);
    cairo_translate(c, 0, LOGO_EYE_Y); cairo_scale(c, 1, blink); cairo_translate(c, 0, -LOGO_EYE_Y);
    cairo_set_source_rgb(c, 0x10 / 255.0, 0x15 / 255.0, 0x1B / 255.0); SHAPE(c, LOGO_EYE_L); SHAPE(c, LOGO_EYE_R); cairo_fill(c);
    cairo_set_source_rgb(c, 1, 1, 1); SHAPE(c, LOGO_SHINE_L); SHAPE(c, LOGO_SHINE_R); cairo_fill(c);
    cairo_restore(c);
    cairo_set_source(c, orange); SHAPE(c, LOGO_BEAK); cairo_fill(c);
    double r, g, b;
    hex(LOGO_MOUTH_COLOR, &r, &g, &b);
    cairo_set_source_rgb(c, r, g, b); cairo_set_line_width(c, 9); SHAPE(c, LOGO_MOUTH); cairo_stroke(c);
    cairo_pattern_destroy(green); cairo_pattern_destroy(orange);
    return FALSE;
}

/* only the logo's area is drawn again, at low priority */
static gboolean tick(gpointer data) {
    (void)data;
    if (!moving) return G_SOURCE_REMOVE;
    gtk_widget_queue_draw(logo);
    return G_SOURCE_CONTINUE;
}
static void stop_moving(void) {
    if (!moving) return;
    moving = FALSE;
    gtk_widget_queue_draw(logo);
}

/* GTK 3 does not follow the desktop's light or dark by itself: asked of the settings portal, only if it runs, for 200 ms at most */
static void follow_dark(void) {
    GDBusConnection* bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (bus == NULL) return;
    GVariant* r = g_dbus_connection_call_sync(bus, "org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop", "org.freedesktop.portal.Settings", "Read",
            g_variant_new("(ss)", "org.freedesktop.appearance", "color-scheme"), G_VARIANT_TYPE("(v)"), G_DBUS_CALL_FLAGS_NO_AUTO_START, 200, NULL, NULL);
    if (r != NULL) {
        GVariant* v = g_variant_get_child_value(r, 0);
        while (g_variant_is_of_type(v, G_VARIANT_TYPE_VARIANT)) { GVariant* in = g_variant_get_variant(v); g_variant_unref(v); v = in; }   /* (Read wraps it twice) */
        const uint32_t scheme = g_variant_is_of_type(v, G_VARIANT_TYPE_UINT32) ? g_variant_get_uint32(v) : 0;   /* 1 dark, 2 light, 0 none told: the theme's own */
        if (scheme == 1 || scheme == 2) g_object_set(gtk_settings_get_default(), "gtk-application-prefer-dark-theme", scheme == 1, NULL);
        g_variant_unref(v);
        g_variant_unref(r);
    }
    g_object_unref(bus);
}

int main(int argc, char** argv) {
    if (argc < 3) { fprintf(stderr, "usage: ahl_splash STATUS VERSION [ICON]\n"); return 2; }
    prctl(PR_SET_PDEATHSIG, SIGTERM);
    if (getppid() == 1) return 0;
    /* the launcher's activation token is the app window's (ahl passes it to the broker), not this one's */
    unsetenv("XDG_ACTIVATION_TOKEN");
    unsetenv("DESKTOP_STARTUP_ID");
    g_set_prgname("io.github.Jimbambuli.AHL");   /* the Wayland app ID: AHL's desktop entry and icon */
    if (!gtk_init_check(&argc, &argv)) return 1;
    t = texts[desktop_language()].t;
    follow_dark();

    GtkWidget* w = gtk_window_new(GTK_WINDOW_TOPLEVEL);
    gtk_window_set_title(GTK_WINDOW(w), "AHL");
    gtk_window_set_icon_name(GTK_WINDOW(w), "io.github.Jimbambuli.AHL");
    /* a title bar of GTK's own that is never shown: a shown empty one took the theme's title bar style (Adwaita: 46 px, black) */
    GtkWidget* titlebar = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0);
    gtk_widget_set_no_show_all(titlebar, TRUE);
    gtk_window_set_titlebar(GTK_WINDOW(w), titlebar);
    /* a phone's screen (Phosh): as wide as the screen and maximized like every app, which the shell does only with a window that may change its size */
    GdkMonitor* monitor = gdk_display_get_monitor(gdk_display_get_default(), 0);
    GdkRectangle screen = {0};
    if (monitor != NULL) gdk_monitor_get_geometry(monitor, &screen);
    const gboolean narrow = screen.width > 0 && screen.width < 600;
    gtk_window_set_resizable(GTK_WINDOW(w), narrow);
    gtk_window_set_type_hint(GTK_WINDOW(w), GDK_WINDOW_TYPE_HINT_SPLASHSCREEN);
    gtk_window_set_position(GTK_WINDOW(w), GTK_WIN_POS_CENTER);
    gtk_window_set_accept_focus(GTK_WINDOW(w), FALSE);   /* the keyboard stays where it is until the app's window takes it */
    gtk_window_set_default_size(GTK_WINDOW(w), narrow ? screen.width : 420, -1);
    if (narrow) gtk_window_maximize(GTK_WINDOW(w));
    g_signal_connect(w, "destroy", G_CALLBACK(gtk_main_quit), NULL);

    GtkWidget* box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 10);
    g_object_set(box, "margin", 32, "valign", narrow ? GTK_ALIGN_CENTER : GTK_ALIGN_FILL, NULL);
    gtk_container_add(GTK_CONTAINER(w), box);
    if (argc > 3) {
        image = gtk_image_new();
        gtk_widget_set_size_request(image, 128, 128);
        gtk_box_pack_start(GTK_BOX(box), image, FALSE, FALSE, 0);
        g_thread_unref(g_thread_new("icon", load_icon, argv[3]));
    } else {
        gboolean animations = TRUE;
        g_object_get(gtk_settings_get_default(), "gtk-enable-animations", &animations, NULL);
        logo = gtk_drawing_area_new();
        gtk_widget_set_size_request(logo, 150, 150);
        g_signal_connect(logo, "draw", G_CALLBACK(draw_logo), NULL);
        gtk_box_pack_start(GTK_BOX(box), logo, FALSE, FALSE, 0);
        moving = animations;
        began = g_get_monotonic_time();
        if (moving) g_timeout_add_full(G_PRIORITY_LOW, FRAME_MS, tick, NULL, NULL);
    }
    GtkWidget* name = gtk_label_new(NULL);
    gtk_label_set_markup(GTK_LABEL(name), "<span size='xx-large' weight='bold'>AHL</span>");
    gtk_box_pack_start(GTK_BOX(box), name, FALSE, FALSE, 0);
    gchar* v = g_strdup_printf(t[T_VERSION], argv[2]);
    GtkWidget* version = gtk_label_new(v);
    gtk_label_set_ellipsize(GTK_LABEL(version), PANGO_ELLIPSIZE_END);
    g_free(v);
    gtk_style_context_add_class(gtk_widget_get_style_context(version), "dim-label");
    gtk_box_pack_start(GTK_BOX(box), version, FALSE, FALSE, 0);
    phase = gtk_label_new(t[T_START]);
    gtk_label_set_ellipsize(GTK_LABEL(phase), PANGO_ELLIPSIZE_END);   /* an app's long name */
    g_object_set(phase, "margin-top", 12, NULL);
    gtk_box_pack_start(GTK_BOX(box), phase, FALSE, FALSE, 0);
    step = gtk_label_new(NULL);
    gtk_label_set_ellipsize(GTK_LABEL(step), PANGO_ELLIPSIZE_END);
    gtk_style_context_add_class(gtk_widget_get_style_context(step), "dim-label");
    PangoAttrList* small = pango_attr_list_new();
    pango_attr_list_insert(small, pango_attr_scale_new(PANGO_SCALE_SMALL));
    gtk_label_set_attributes(GTK_LABEL(step), small);
    pango_attr_list_unref(small);
    gtk_box_pack_start(GTK_BOX(box), step, FALSE, FALSE, 0);
    bar = gtk_progress_bar_new();
    gtk_box_pack_start(GTK_BOX(box), bar, FALSE, FALSE, 0);
    detail = gtk_label_new(NULL);
    gtk_label_set_line_wrap(GTK_LABEL(detail), TRUE);
    gtk_label_set_max_width_chars(GTK_LABEL(detail), narrow ? 32 : 48);
    gtk_label_set_selectable(GTK_LABEL(detail), TRUE);
    gtk_box_pack_start(GTK_BOX(box), detail, FALSE, FALSE, 0);
    close_button = gtk_button_new_with_label(t[T_CLOSE]);
    gtk_widget_set_halign(close_button, GTK_ALIGN_CENTER);
    g_signal_connect_swapped(close_button, "clicked", G_CALLBACK(gtk_widget_destroy), w);
    gtk_box_pack_start(GTK_BOX(box), close_button, FALSE, FALSE, 0);

    gtk_widget_show_all(w);
    gtk_widget_hide(detail);
    gtk_widget_hide(close_button);
    changed_at = g_get_monotonic_time();
    if (poll_status(NULL) == G_SOURCE_REMOVE) return 0;   /* done before it was shown */
    g_timeout_add(100, poll_status, NULL);
    gtk_main();
    return 0;
}
