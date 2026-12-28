/* ahl_splash STATUS VERSION [ICON]: AHL's splash screen while the world starts (broker/ahl). Shows icon, name, version, the phase and its step, which the file STATUS, open as its standard input, tells (one line each, in order):
     start                the world starts: its broker
     services I N NAME    the world's step I of N (ahl.SystemServices)
     app                  the world serves (ahl)
     app LABEL            the app LABEL starts (ahl.Splash)
     appstep I N NAME     its step I of N (task, sandbox, process)
     done                 the app's first window is there (ahl.DesktopTasks), or none comes while the desktop is idle (ahl.Shell): the splash ends
     first                AHL's first start: what comes of it
     error TEXT           the start failed: TEXT with a button to close
     need KEY [ARG]       the system lacks what AHL needs (needs[] below), told in the desktop's language; allow, updated: with a button for it, exit status ALLOWED
     removed FILE         AHL is removed, its FILE is left
     backup               the backup is written (broker/backup.sh), restore: it is read; with a button to cancel, exit status ALLOWED too
     percent N            how much of it is done
   The bar is the share of the phase's steps done. Without ICON the logo is drawn from the icon's shapes (splash-logo.h) and moves: waves at the antennas' balls, a slight sway, now and then a blink, at most 20 frames a second, only its area; it stands still when the desktop switched animations off and when the start failed. With ICON (an app's) that file stands still. Ends with its parent (ahl). GTK 3, on Wayland natively. */
#include <gtk/gtk.h>
#include <inttypes.h>
#include <math.h>
#include <signal.h>
#include <string.h>
#include <sys/prctl.h>
#include <unistd.h>
#include "splash-logo.h"

enum { T_START, T_STARTING, T_APP, T_FAILED, T_CLOSE, T_VERSION, T_FIRST, T_ALLOW, T_ALLOW_DO, T_PROGRAMS, T_GLIBC, T_VULKAN, T_USERNS, T_FUSE, T_REMOVED, T_REMOVED_FILE, T_UPDATED, T_RESTART_DO, T_BACKUP, T_RESTORE, T_CANCEL, T_CLOSED, T_COUNT };

/* a regional entry has only the texts that differ from its language's, the entry after it */
static const struct { const char* lang; const char* t[T_COUNT]; } texts[] = {
    {"en", {"Starting AHL …", "Starting %s …", "Opening the app …", "AHL could not start", "Close", "Version %s",
        "The first start takes a little longer. AHL is then in the desktop's app menu.",
        "This system lets only programs it knows make sandboxes, and AHL runs every app in one. Allow it once; the system asks for your password.",
        "Allow",
        "These programs are missing: %s. Install them with the desktop's software centre and start AHL again.",
        "This system is too old for AHL or of another kind: AHL needs glibc %s or newer.",
        "There is no Vulkan graphics driver. Install the one for your graphics card (Mesa's package: mesa-vulkan-drivers) and start AHL again.",
        "User namespaces are switched off on this system; AHL needs them for its sandboxes. To switch them on, in a terminal: %s",
        "FUSE is not available on this system; AHL needs it for the apps' shared storage. To switch it on, in a terminal: %s",
        "AHL is removed",
        "You can now delete the file: %s",
        "AHL was updated and has to restart before it opens an app. The apps that are open are closed; unsaved work in them may be lost.",
        "Restart AHL",
        "Backing up apps and data …", "Restoring apps and data …", "Cancel",
        "The driver finds your graphics card, but not in AHL's sandbox: it lacks a device file (%s). Write it into ~/.config/ahl/gpu-devices, one a line, and start AHL again."}},
    {"cs", {"Spouští se AHL …", "Spouští se %s …", "Otevírá se aplikace …", "AHL se nepodařilo spustit", "Zavřít", "Verze %s",
        "První spuštění trvá trochu déle. AHL pak najdete v nabídce aplikací.",
        "Tento systém dovoluje sandboxy jen programům, které zná, a AHL v nich spouští každou aplikaci. Povolte to jednou; systém se zeptá na heslo.",
        "Povolit",
        "Chybí tyto programy: %s. Nainstalujte je ve správci softwaru a spusťte AHL znovu.",
        "Tento systém je pro AHL příliš starý nebo jiného druhu: AHL potřebuje glibc %s nebo novější.",
        "Chybí grafický ovladač Vulkan. Nainstalujte ovladač své grafické karty (balíček Mesa: mesa-vulkan-drivers) a spusťte AHL znovu.",
        "Uživatelské jmenné prostory jsou v tomto systému vypnuté; AHL je potřebuje pro sandboxy. Zapnutí v terminálu: %s",
        "FUSE v tomto systému není k dispozici; AHL ho potřebuje pro sdílené úložiště aplikací. Zapnutí v terminálu: %s",
        "AHL je odebráno",
        "Nyní můžete smazat soubor: %s",
        "AHL bylo aktualizováno a před otevřením aplikace se musí restartovat. Otevřené aplikace se zavřou; neuložená práce v nich se může ztratit.",
        "Restartovat AHL",
        "Zálohují se aplikace a data …", "Obnovují se aplikace a data …", "Zrušit",
        "Ovladač najde vaši grafickou kartu, ale ne v sandboxu AHL: chybí mu soubor zařízení (%s). Zapište ho do ~/.config/ahl/gpu-devices, na každý řádek jeden, a spusťte AHL znovu."}},
    {"de_CH", {[T_CLOSE] = "Schliessen"}},
    {"de", {"AHL wird gestartet …", "%s wird gestartet …", "App wird geöffnet …", "AHL konnte nicht starten", "Schließen", "Version %s",
        "Der erste Start dauert etwas länger. Danach steht AHL im App-Menü des Desktops.",
        "Dieses System erlaubt Sandboxes nur Programmen, die es kennt, und AHL führt jede App in einer aus. Einmal erlauben; das System fragt nach deinem Passwort.",
        "Erlauben",
        "Diese Programme fehlen: %s. In der Software-Verwaltung installieren und AHL neu starten.",
        "Dieses System ist für AHL zu alt oder anderer Art: AHL braucht glibc %s oder neuer.",
        "Es fehlt ein Vulkan-Grafiktreiber. Den Treiber der Grafikkarte installieren (Mesa: Paket mesa-vulkan-drivers) und AHL neu starten.",
        "User Namespaces sind auf diesem System ausgeschaltet; AHL braucht sie für seine Sandboxes. Einschalten im Terminal: %s",
        "FUSE ist auf diesem System nicht verfügbar; AHL braucht es für den gemeinsamen Speicher der Apps. Einschalten im Terminal: %s",
        "AHL ist entfernt",
        "Diese Datei kannst du jetzt löschen: %s",
        "AHL wurde aktualisiert und muss neu starten, bevor es eine App öffnet. Die offenen Apps werden geschlossen; nicht gespeicherte Arbeit darin kann verloren gehen.",
        "AHL neu starten",
        "Apps und Daten werden gesichert …", "Apps und Daten werden zurückgeholt …", "Abbrechen",
        "Der Treiber findet Ihre Grafikkarte, aber nicht in AHLs Sandbox: Ihm fehlt eine Gerätedatei (%s). Tragen Sie sie in ~/.config/ahl/gpu-devices ein, eine je Zeile, und starten Sie AHL neu."}},
    {"es", {"Iniciando AHL …", "Iniciando %s …", "Abriendo la aplicación …", "No se pudo iniciar AHL", "Cerrar", "Versión %s",
        "El primer inicio tarda un poco más. Después AHL está en el menú de aplicaciones.",
        "Este sistema solo permite sandboxes a los programas que conoce, y AHL ejecuta cada app en una. Permítelo una vez; el sistema pide tu contraseña.",
        "Permitir",
        "Faltan estos programas: %s. Instálalos en el centro de software y vuelve a iniciar AHL.",
        "Este sistema es demasiado antiguo para AHL o de otro tipo: AHL necesita glibc %s o posterior.",
        "Falta un controlador gráfico Vulkan. Instala el de tu tarjeta gráfica (paquete de Mesa: mesa-vulkan-drivers) y vuelve a iniciar AHL.",
        "Los espacios de nombres de usuario están desactivados; AHL los necesita para sus sandboxes. Para activarlos, en un terminal: %s",
        "FUSE no está disponible en este sistema; AHL lo necesita para el almacenamiento compartido de las apps. Para activarlo, en un terminal: %s",
        "AHL se ha quitado",
        "Ya puedes borrar el archivo: %s",
        "AHL se ha actualizado y debe reiniciarse antes de abrir una aplicación. Las aplicaciones abiertas se cierran; el trabajo sin guardar puede perderse.",
        "Reiniciar AHL",
        "Guardando las apps y los datos …", "Restaurando las apps y los datos …", "Cancelar",
        "El controlador encuentra tu tarjeta gráfica, pero no en el sandbox de AHL: le falta un archivo de dispositivo (%s). Escríbelo en ~/.config/ahl/gpu-devices, uno por línea, y vuelve a iniciar AHL."}},
    {"fr", {"Démarrage d'AHL …", "Démarrage de %s …", "Ouverture de l'application …", "AHL n'a pas pu démarrer", "Fermer", "Version %s",
        "Le premier démarrage prend un peu plus de temps. AHL se trouve ensuite dans le menu des applications.",
        "Ce système n'autorise les sandbox qu'aux programmes qu'il connaît, et AHL exécute chaque appli dans une sandbox. Autorisez-le une fois ; le système demande votre mot de passe.",
        "Autoriser",
        "Ces programmes manquent : %s. Installez-les avec le gestionnaire de logiciels et relancez AHL.",
        "Ce système est trop ancien pour AHL ou d'un autre type : AHL a besoin de glibc %s ou plus récent.",
        "Il manque un pilote graphique Vulkan. Installez celui de votre carte graphique (paquet de Mesa : mesa-vulkan-drivers) et relancez AHL.",
        "Les espaces de noms utilisateur sont désactivés ; AHL en a besoin pour ses sandbox. Pour les activer, dans un terminal : %s",
        "FUSE n'est pas disponible sur ce système ; AHL en a besoin pour le stockage partagé des applis. Pour l'activer, dans un terminal : %s",
        "AHL est supprimé",
        "Vous pouvez maintenant supprimer le fichier : %s",
        "AHL a été mis à jour et doit redémarrer avant d'ouvrir une application. Les applications ouvertes seront fermées ; le travail non enregistré peut être perdu.",
        "Redémarrer AHL",
        "Sauvegarde des applis et des données …", "Restauration des applis et des données …", "Annuler",
        "Le pilote trouve votre carte graphique, mais pas dans le bac à sable d'AHL : il lui manque un fichier de périphérique (%s). Inscrivez-le dans ~/.config/ahl/gpu-devices, un par ligne, et relancez AHL."}},
    {"it", {"Avvio di AHL …", "Avvio di %s …", "Apertura dell'app …", "Impossibile avviare AHL", "Chiudi", "Versione %s",
        "Il primo avvio dura un po' di più. Poi AHL si trova nel menu delle applicazioni.",
        "Questo sistema consente le sandbox solo ai programmi che conosce, e AHL esegue ogni app in una sandbox. Consentilo una volta; il sistema chiede la password.",
        "Consenti",
        "Mancano questi programmi: %s. Installali dal centro software e riavvia AHL.",
        "Questo sistema è troppo vecchio per AHL o di altro tipo: AHL richiede glibc %s o successiva.",
        "Manca un driver grafico Vulkan. Installa quello della tua scheda grafica (pacchetto Mesa: mesa-vulkan-drivers) e riavvia AHL.",
        "Gli spazi dei nomi utente sono disattivati; AHL ne ha bisogno per le sandbox. Per attivarli, in un terminale: %s",
        "FUSE non è disponibile su questo sistema; AHL ne ha bisogno per la memoria condivisa delle app. Per attivarlo, in un terminale: %s",
        "AHL è stato rimosso",
        "Ora puoi eliminare il file: %s",
        "AHL è stato aggiornato e deve riavviarsi prima di aprire un'app. Le app aperte vengono chiuse; il lavoro non salvato può andare perso.",
        "Riavvia AHL",
        "Backup di app e dati …", "Ripristino di app e dati …", "Annulla",
        "Il driver trova la tua scheda grafica, ma non nella sandbox di AHL: gli manca un file di dispositivo (%s). Scrivilo in ~/.config/ahl/gpu-devices, uno per riga, e riavvia AHL."}},
    {"ja", {"AHL を起動しています…", "%s を起動しています…", "アプリを開いています…", "AHL を起動できませんでした", "閉じる", "バージョン %s",
        "初回の起動には少し時間がかかります。その後、AHL はアプリメニューに表示されます。",
        "このシステムは登録されたプログラムにのみサンドボックスを許可します。AHL は各アプリをサンドボックスで実行します。一度だけ許可してください。パスワードの入力が求められます。",
        "許可",
        "次のプログラムがありません: %s。ソフトウェアセンターでインストールし、AHL をもう一度起動してください。",
        "このシステムは古いか、種類が異なります。AHL には glibc %s 以降が必要です。",
        "Vulkan グラフィックドライバーがありません。グラフィックカード用のドライバー (Mesa: mesa-vulkan-drivers) をインストールし、AHL をもう一度起動してください。",
        "ユーザー名前空間が無効です。AHL のサンドボックスに必要です。端末で有効にするには: %s",
        "このシステムでは FUSE を利用できません。AHL のアプリの共有ストレージに必要です。端末で有効にするには: %s",
        "AHL を削除しました",
        "次のファイルを削除できます: %s",
        "AHL が更新されました。アプリを開く前に AHL の再起動が必要です。開いているアプリは閉じられ、保存していない作業は失われることがあります。",
        "AHL を再起動",
        "アプリとデータをバックアップしています…", "アプリとデータを復元しています…", "キャンセル",
        "ドライバーはグラフィックカードを検出しますが、AHL のサンドボックス内では検出できません。デバイスファイル (%s) が不足しています。~/.config/ahl/gpu-devices に 1 行に 1 つずつ書き、AHL をもう一度起動してください。"}},
    {"nl", {"AHL wordt gestart …", "%s wordt gestart …", "App wordt geopend …", "AHL kon niet starten", "Sluiten", "Versie %s",
        "De eerste start duurt iets langer. Daarna staat AHL in het toepassingenmenu.",
        "Dit systeem staat sandboxes alleen toe aan programma's die het kent, en AHL voert elke app in een sandbox uit. Sta het één keer toe; het systeem vraagt om je wachtwoord.",
        "Toestaan",
        "Deze programma's ontbreken: %s. Installeer ze via het softwarecentrum en start AHL opnieuw.",
        "Dit systeem is te oud voor AHL of van een andere soort: AHL heeft glibc %s of nieuwer nodig.",
        "Er is geen Vulkan-stuurprogramma. Installeer dat van je grafische kaart (Mesa-pakket: mesa-vulkan-drivers) en start AHL opnieuw.",
        "Gebruikersnaamruimten zijn uitgeschakeld; AHL heeft ze nodig voor zijn sandboxes. Inschakelen in een terminal: %s",
        "FUSE is niet beschikbaar op dit systeem; AHL heeft het nodig voor de gedeelde opslag van de apps. Inschakelen in een terminal: %s",
        "AHL is verwijderd",
        "Je kunt dit bestand nu verwijderen: %s",
        "AHL is bijgewerkt en moet opnieuw starten voordat het een app opent. De geopende apps worden gesloten; niet-opgeslagen werk kan verloren gaan.",
        "AHL opnieuw starten",
        "Back-up van apps en gegevens …", "Apps en gegevens worden teruggezet …", "Annuleren",
        "Het stuurprogramma vindt je grafische kaart, maar niet in de sandbox van AHL: er ontbreekt een apparaatbestand (%s). Zet het in ~/.config/ahl/gpu-devices, één per regel, en start AHL opnieuw."}},
    {"pl", {"Uruchamianie AHL …", "Uruchamianie: %s …", "Otwieranie aplikacji …", "Nie udało się uruchomić AHL", "Zamknij", "Wersja %s",
        "Pierwsze uruchomienie trwa trochę dłużej. Potem AHL jest w menu aplikacji.",
        "Ten system pozwala tworzyć piaskownice tylko znanym programom, a AHL uruchamia w nich każdą aplikację. Zezwól na to raz; system zapyta o hasło.",
        "Zezwól",
        "Brakuje programów: %s. Zainstaluj je w centrum oprogramowania i uruchom AHL ponownie.",
        "Ten system jest za stary dla AHL lub innego rodzaju: AHL wymaga glibc %s lub nowszego.",
        "Brakuje sterownika graficznego Vulkan. Zainstaluj sterownik swojej karty (pakiet Mesa: mesa-vulkan-drivers) i uruchom AHL ponownie.",
        "Przestrzenie nazw użytkownika są wyłączone; AHL potrzebuje ich do piaskownic. Aby je włączyć, w terminalu: %s",
        "FUSE nie jest dostępny w tym systemie; AHL potrzebuje go do pamięci współdzielonej aplikacji. Aby go włączyć, w terminalu: %s",
        "AHL został usunięty",
        "Możesz teraz usunąć plik: %s",
        "AHL zostało zaktualizowane i musi uruchomić się ponownie, zanim otworzy aplikację. Otwarte aplikacje zostaną zamknięte; niezapisana praca może zostać utracona.",
        "Uruchom AHL ponownie",
        "Tworzenie kopii aplikacji i danych …", "Przywracanie aplikacji i danych …", "Anuluj",
        "Sterownik znajduje kartę graficzną, ale nie w piaskownicy AHL: brakuje mu pliku urządzenia (%s). Wpisz go do ~/.config/ahl/gpu-devices, po jednym w wierszu, i uruchom AHL ponownie."}},
    {"pt", {"Iniciando o AHL …", "Iniciando %s …", "Abrindo o app …", "Não foi possível iniciar o AHL", "Fechar", "Versão %s",
        "O primeiro início demora um pouco mais. Depois o AHL fica no menu de aplicativos.",
        "Este sistema só permite sandboxes a programas que conhece, e o AHL executa cada app em uma. Permita uma vez; o sistema pede sua senha.",
        "Permitir",
        "Faltam estes programas: %s. Instale-os na central de programas e inicie o AHL novamente.",
        "Este sistema é antigo demais para o AHL ou de outro tipo: o AHL precisa da glibc %s ou mais nova.",
        "Falta um driver gráfico Vulkan. Instale o da sua placa de vídeo (pacote do Mesa: mesa-vulkan-drivers) e inicie o AHL novamente.",
        "Os namespaces de usuário estão desativados; o AHL precisa deles para suas sandboxes. Para ativá-los, em um terminal: %s",
        "O FUSE não está disponível neste sistema; o AHL precisa dele para o armazenamento compartilhado dos apps. Para ativá-lo, em um terminal: %s",
        "O AHL foi removido",
        "Agora você pode excluir o arquivo: %s",
        "O AHL foi atualizado e precisa reiniciar antes de abrir um aplicativo. Os aplicativos abertos serão fechados; o trabalho não salvo pode ser perdido.",
        "Reiniciar o AHL",
        "Fazendo backup dos apps e dados …", "Restaurando os apps e dados …", "Cancelar",
        "O driver encontra sua placa de vídeo, mas não na sandbox do AHL: falta um arquivo de dispositivo (%s). Escreva-o em ~/.config/ahl/gpu-devices, um por linha, e inicie o AHL novamente."}},
    {"ru", {"Запуск AHL …", "Запуск %s …", "Открытие приложения …", "Не удалось запустить AHL", "Закрыть", "Версия %s",
        "Первый запуск длится немного дольше. Затем AHL появится в меню приложений.",
        "Эта система разрешает песочницы только известным ей программам, а AHL запускает в них каждое приложение. Разрешите один раз; система спросит пароль.",
        "Разрешить",
        "Не хватает программ: %s. Установите их в центре приложений и запустите AHL снова.",
        "Эта система слишком старая для AHL или другого вида: AHL нужна glibc %s или новее.",
        "Нет графического драйвера Vulkan. Установите драйвер вашей видеокарты (пакет Mesa: mesa-vulkan-drivers) и запустите AHL снова.",
        "Пользовательские пространства имён отключены; они нужны AHL для песочниц. Включить в терминале: %s",
        "FUSE недоступен в этой системе; он нужен AHL для общего хранилища приложений. Включить в терминале: %s",
        "AHL удалён",
        "Теперь можно удалить файл: %s",
        "AHL обновлён и должен перезапуститься, прежде чем открыть приложение. Открытые приложения будут закрыты; несохранённая работа может быть потеряна.",
        "Перезапустить AHL",
        "Копирование приложений и данных …", "Восстановление приложений и данных …", "Отмена",
        "Драйвер находит вашу видеокарту, но не в песочнице AHL: ему не хватает файла устройства (%s). Впишите его в ~/.config/ahl/gpu-devices, по одному в строке, и запустите AHL снова."}},
    {"uk", {"Запуск AHL …", "Запуск %s …", "Відкриття застосунку …", "Не вдалося запустити AHL", "Закрити", "Версія %s",
        "Перший запуск триває трохи довше. Потім AHL буде в меню програм.",
        "Ця система дозволяє пісочниці лише відомим їй програмам, а AHL запускає в них кожен застосунок. Дозвольте один раз; система запитає пароль.",
        "Дозволити",
        "Бракує програм: %s. Установіть їх у центрі програм і запустіть AHL знову.",
        "Ця система застара для AHL або іншого виду: AHL потрібна glibc %s або новіша.",
        "Немає графічного драйвера Vulkan. Установіть драйвер вашої відеокарти (пакет Mesa: mesa-vulkan-drivers) і запустіть AHL знову.",
        "Простори імен користувача вимкнено; вони потрібні AHL для пісочниць. Увімкнути в терміналі: %s",
        "FUSE недоступний у цій системі; він потрібен AHL для спільного сховища застосунків. Увімкнути в терміналі: %s",
        "AHL видалено",
        "Тепер можна видалити файл: %s",
        "AHL оновлено, і він має перезапуститися, перш ніж відкрити застосунок. Відкриті застосунки буде закрито; незбережену роботу може бути втрачено.",
        "Перезапустити AHL",
        "Копіювання застосунків і даних …", "Відновлення застосунків і даних …", "Скасувати",
        "Драйвер знаходить вашу відеокарту, але не в пісочниці AHL: йому бракує файлу пристрою (%s). Впишіть його в ~/.config/ahl/gpu-devices, по одному в рядку, і запустіть AHL знову."}},
    {"zh", {"正在启动 AHL…", "正在启动 %s…", "正在打开应用…", "无法启动 AHL", "关闭", "版本 %s",
        "首次启动需要稍长时间。之后可在应用菜单中找到 AHL。",
        "此系统只允许已知程序创建沙盒,而 AHL 在沙盒中运行每个应用。请允许一次;系统会要求输入密码。",
        "允许",
        "缺少以下程序:%s。请在软件中心安装后重新启动 AHL。",
        "此系统过旧或类型不同:AHL 需要 glibc %s 或更新版本。",
        "没有 Vulkan 图形驱动。请安装显卡的驱动(Mesa 软件包:mesa-vulkan-drivers),然后重新启动 AHL。",
        "此系统已关闭用户命名空间;AHL 的沙盒需要它。在终端中开启:%s",
        "此系统无法使用 FUSE;AHL 需要它来提供应用的共享存储。在终端中开启:%s",
        "AHL 已移除",
        "现在可以删除此文件:%s",
        "AHL 已更新，需要重新启动后才能打开应用。已打开的应用将被关闭，其中未保存的内容可能会丢失。",
        "重新启动 AHL",
        "正在备份应用和数据…", "正在恢复应用和数据…", "取消",
        "驱动能找到您的显卡,但在 AHL 的沙盒中找不到:缺少设备文件(%s)。请将其写入 ~/.config/ahl/gpu-devices,每行一个,然后重新启动 AHL。"}},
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

static const char* t[T_COUNT];
static GtkWidget *phase, *step, *bar, *detail, *close_button;
static GtkWidget *allow_button, *cancel_button;
enum { ALLOWED = 10 };
static int result;
static const struct { const char* key; int text, button; } needs[] = {{"allow", T_ALLOW, T_ALLOW_DO}, {"updated", T_UPDATED, T_RESTART_DO}, {"programs", T_PROGRAMS}, {"glibc", T_GLIBC}, {"vulkan", T_VULKAN}, {"closed", T_CLOSED}, {"userns", T_USERNS}, {"fuse", T_FUSE}};
static gint64 stays;         /* how long a message is left on the screen, in s */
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

/* a message to be read, with a button to close */
static void message(const char* title, const char* text, gint64 seconds) {
    failed = TRUE;
    stays = seconds;
    stop_moving();
    gtk_label_set_text(GTK_LABEL(phase), title);
    gtk_label_set_text(GTK_LABEL(detail), text);
    gtk_widget_hide(bar);
    gtk_widget_hide(step);
    gtk_widget_show(detail);
    gtk_widget_show(close_button);
}
static void message_with(const char* title, const char* format, const char* arg) {
    gchar* text = g_strdup_printf(format, arg);
    message(title, text, 600);
    g_free(text);
}
static void need(const char* what) {
    const char* arg = strchr(what, ' ');
    const size_t n = arg != NULL ? (size_t)(arg - what) : strlen(what);
    for (size_t i = 0; i < G_N_ELEMENTS(needs); i++)
        if (strlen(needs[i].key) == n && strncmp(what, needs[i].key, n) == 0) {
            message_with(needs[i].button ? "" : t[T_FAILED], t[needs[i].text], arg != NULL ? arg + 1 : "");
            if (needs[i].button) {
                gtk_button_set_label(GTK_BUTTON(allow_button), t[needs[i].button]);
                gtk_widget_show(allow_button);
            }
            return;
        }
    message(t[T_FAILED], what, 600);
}
static void allowed(void) { result = ALLOWED; gtk_main_quit(); }

static gboolean status(const char* line) {
    uint32_t i = 0, n = 0;
    int at = 0;
    if (strcmp(line, "done") == 0) return FALSE;
    if (strncmp(line, "error ", 6) == 0) {
        message(t[T_FAILED], line + 6, 60);
    } else if (strncmp(line, "need ", 5) == 0) {
        need(line + 5);
    } else if (strncmp(line, "removed ", 8) == 0) {
        message_with(t[T_REMOVED], t[T_REMOVED_FILE], line + 8);
    } else if (strcmp(line, "backup") == 0 || strcmp(line, "restore") == 0) {
        gtk_label_set_text(GTK_LABEL(phase), t[*line == 'b' ? T_BACKUP : T_RESTORE]);
        gtk_widget_show(cancel_button);
    } else if (sscanf(line, "percent %" SCNu32, &i) == 1 && i <= 100) {
        gtk_progress_bar_set_fraction(GTK_PROGRESS_BAR(bar), i / 100.0);
    } else if (strcmp(line, "first") == 0) {
        gtk_label_set_text(GTK_LABEL(detail), t[T_FIRST]);
        gtk_widget_show(detail);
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
    /* nothing new for 10 minutes (a message shown: its time): not left on the screen */
    if (now - changed_at > (failed ? stays : 600) * G_USEC_PER_SEC) { gtk_main_quit(); return G_SOURCE_REMOVE; }
    return G_SOURCE_CONTINUE;
}

/* The icon is drawn beside the window, not before it: gdk-pixbuf's loader (glycin) starts a sandbox for it */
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
    const size_t lang = desktop_language();
    for (size_t i = 0; i < T_COUNT; i++) t[i] = texts[lang].t[i] != NULL ? texts[lang].t[i] : texts[lang + 1].t[i];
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
    gtk_label_set_justify(GTK_LABEL(detail), GTK_JUSTIFY_CENTER);
    gtk_label_set_max_width_chars(GTK_LABEL(detail), narrow ? 32 : 48);
    gtk_label_set_selectable(GTK_LABEL(detail), TRUE);
    gtk_box_pack_start(GTK_BOX(box), detail, FALSE, FALSE, 0);
    close_button = gtk_button_new_with_label(t[T_CLOSE]);
    gtk_widget_set_halign(close_button, GTK_ALIGN_CENTER);
    g_signal_connect_swapped(close_button, "clicked", G_CALLBACK(gtk_widget_destroy), w);
    gtk_box_pack_start(GTK_BOX(box), close_button, FALSE, FALSE, 0);

    allow_button = gtk_button_new_with_label(t[T_ALLOW_DO]);
    gtk_widget_set_halign(allow_button, GTK_ALIGN_CENTER);
    gtk_style_context_add_class(gtk_widget_get_style_context(allow_button), GTK_STYLE_CLASS_SUGGESTED_ACTION);
    g_signal_connect(allow_button, "clicked", G_CALLBACK(allowed), NULL);
    gtk_box_pack_start(GTK_BOX(box), allow_button, FALSE, FALSE, 0);
    gtk_box_reorder_child(GTK_BOX(box), close_button, -1);
    cancel_button = gtk_button_new_with_label(t[T_CANCEL]);
    gtk_widget_set_halign(cancel_button, GTK_ALIGN_CENTER);
    g_signal_connect(cancel_button, "clicked", G_CALLBACK(allowed), NULL);
    gtk_box_pack_start(GTK_BOX(box), cancel_button, FALSE, FALSE, 0);

    gtk_widget_show_all(w);
    gtk_widget_hide(detail);
    gtk_widget_hide(close_button);
    gtk_widget_hide(allow_button);
    gtk_widget_hide(cancel_button);
    changed_at = g_get_monotonic_time();
    if (poll_status(NULL) == G_SOURCE_REMOVE) return 0;   /* done before it was shown */
    g_timeout_add(100, poll_status, NULL);
    gtk_main();
    return result;
}
