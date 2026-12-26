/* ahl_splash STATUS VERSION [ICON]: AHL's splash screen while the world starts (broker/ahl). Shows icon, name, version, the phase and its step, which STATUS tells (one line each, in order):
     start                the world starts: its broker
     services I N NAME    the world's step I of N (ahl.SystemServices)
     app                  the world serves (ahl)
     app LABEL            the app LABEL starts (ahl.Splash)
     appstep I N NAME     its step I of N (task, sandbox, process)
     done                 the app's first window is there (ahl.DesktopTasks): the splash ends
     error TEXT           the start failed: TEXT with a button to close
   The bar is the share of the phase's steps done. ICON: its file. Ends with its parent (ahl). GTK 3, on Wayland natively. */
#include <gtk/gtk.h>
#include <inttypes.h>
#include <signal.h>
#include <string.h>
#include <sys/prctl.h>
#include <unistd.h>

enum { T_START, T_STARTING, T_APP, T_FAILED, T_CLOSE, T_VERSION, T_COUNT };

static const struct { const char* lang; const char* t[T_COUNT]; } texts[] = {
    {"en", {"Starting Android …", "Starting %s …", "Opening the app …", "AHL could not start", "Close", "Version %s"}},
    {"cs", {"Spouští se Android …", "Spouští se %s …", "Otevírá se aplikace …", "AHL se nepodařilo spustit", "Zavřít", "Verze %s"}},
    {"de", {"Android wird gestartet …", "%s wird gestartet …", "App wird geöffnet …", "AHL konnte nicht starten", "Schliessen", "Version %s"}},
    {"es", {"Iniciando Android …", "Iniciando %s …", "Abriendo la aplicación …", "No se pudo iniciar AHL", "Cerrar", "Versión %s"}},
    {"fr", {"Démarrage d'Android …", "Démarrage de %s …", "Ouverture de l'application …", "AHL n'a pas pu démarrer", "Fermer", "Version %s"}},
    {"it", {"Avvio di Android …", "Avvio di %s …", "Apertura dell'app …", "Impossibile avviare AHL", "Chiudi", "Versione %s"}},
    {"ja", {"Android を起動しています…", "%s を起動しています…", "アプリを開いています…", "AHL を起動できませんでした", "閉じる", "バージョン %s"}},
    {"nl", {"Android wordt gestart …", "%s wordt gestart …", "App wordt geopend …", "AHL kon niet starten", "Sluiten", "Versie %s"}},
    {"pl", {"Uruchamianie Androida …", "Uruchamianie: %s …", "Otwieranie aplikacji …", "Nie udało się uruchomić AHL", "Zamknij", "Wersja %s"}},
    {"pt", {"Iniciando o Android …", "Iniciando %s …", "Abrindo o app …", "Não foi possível iniciar o AHL", "Fechar", "Versão %s"}},
    {"ru", {"Запуск Android …", "Запуск %s …", "Открытие приложения …", "Не удалось запустить AHL", "Закрыть", "Версия %s"}},
    {"uk", {"Запуск Android …", "Запуск %s …", "Відкриття застосунку …", "Не вдалося запустити AHL", "Закрити", "Версія %s"}},
    {"zh", {"正在启动 Android…", "正在启动 %s…", "正在打开应用…", "无法启动 AHL", "关闭", "版本 %s"}},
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

static const char* status_path;
static const char* const* t;
static GtkWidget *phase, *step, *bar, *detail, *close_button;
static gsize seen;           /* the status's bytes read */
static gint64 changed_at;    /* monotonic µs of the last change */
static gboolean failed, app; /* the app's phase begun */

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
    if (!failed && g_file_get_contents(status_path, &text, &len, NULL) && len > seen) {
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

int main(int argc, char** argv) {
    if (argc < 3) { fprintf(stderr, "usage: ahl_splash STATUS VERSION [ICON]\n"); return 2; }
    prctl(PR_SET_PDEATHSIG, SIGTERM);
    if (getppid() == 1) return 0;
    /* the launcher's activation token is the app window's (ahl passes it to the broker), not this one's */
    unsetenv("XDG_ACTIVATION_TOKEN");
    unsetenv("DESKTOP_STARTUP_ID");
    g_set_prgname("io.github.Jimbambuli.AHL");   /* the Wayland app ID: AHL's desktop entry and icon */
    if (!gtk_init_check(&argc, &argv)) return 1;
    status_path = argv[1];
    t = texts[desktop_language()].t;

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
