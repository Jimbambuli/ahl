//! What a message says, in the desktop's language. %s: the one value a text has.

use std::env;

#[derive(Clone, Copy, Debug)]
pub struct Texts {
    pub language: &'static str,
    pub failed: &'static str,
    pub allow: &'static str,
    pub allow_do: &'static str,
    pub programs: &'static str,
    pub glibc: &'static str,
    pub vulkan: &'static str,
    pub userns: &'static str,
    pub fuse: &'static str,
    pub removed: &'static str,
    pub removed_file: &'static str,
    pub updated: &'static str,
    pub restart_do: &'static str,
    pub backup: &'static str,
    pub restore: &'static str,
    pub cancel: &'static str,
    pub closed: &'static str,
    pub hidden: &'static str,
    pub old: &'static str,
    pub services: &'static str,
    pub again: &'static str,
    pub off: &'static str,
    pub not_started: &'static str,
}

/// TEXT with VALUE in its place.
pub fn with(text: &str, value: &str) -> String {
    text.replacen("%s", value, 1)
}

/// The texts of the desktop's language: LANGUAGE's first that there is, unless the locale is C; else the locale's.
pub fn of_desktop() -> Texts {
    let set = |name| env::var(name).ok().filter(|v| !v.is_empty());
    let locale = ["LC_ALL", "LC_MESSAGES", "LANG"].into_iter().find_map(set).unwrap_or_default();
    of(&locale, &set("LANGUAGE").unwrap_or_default())
}

pub fn of(locale: &str, languages: &str) -> Texts {
    let english = ALL[0];
    if locale.is_empty() || locale == "C" || locale.starts_with("C.") || locale == "POSIX" {
        return english;
    }
    let mut wanted = languages.split(':').filter(|l| !l.is_empty()).chain([locale]);
    wanted.find_map(named).unwrap_or(english)
}

/// The texts for LOCALE: LANGUAGE[_TERRITORY][.CODESET][@MODIFIER].
fn named(locale: &str) -> Option<Texts> {
    let place = locale.split(['.', '@']).next()?;
    let (language, territory) = place.split_once('_').unwrap_or((place, ""));
    let texts = *ALL.iter().find(|t| t.language == language)?;
    match (language, territory) {
        ("zh", "" | "CN" | "SG") => Some(texts),
        ("zh", _) => None, // (the texts are in simplified characters)
        _ => Some(texts),
    }
}

const ALL: &[Texts] = &[
    Texts {
        language: "en",
        failed: "AHL could not start",
        allow: "This system lets only programs it knows make sandboxes, and AHL runs every app in one. Allow it once; the system asks for your password.",
        allow_do: "Allow",
        programs: "These programs are missing: %s. Install them with the desktop's software centre and start AHL again.",
        glibc: "This system is too old for AHL or of another kind: AHL needs glibc %s or newer.",
        vulkan: "There is no Vulkan graphics driver. Install the one for your graphics card (Mesa's package: mesa-vulkan-drivers) and start AHL again.",
        userns: "User namespaces are switched off on this system; AHL needs them for its sandboxes. To switch them on, in a terminal: %s",
        fuse: "FUSE is not available on this system; AHL needs it for the apps' shared storage. To switch it on, in a terminal: %s",
        removed: "AHL is removed",
        removed_file: "You can now delete the file: %s",
        updated: "AHL was updated and has to restart before it opens an app. The apps that are open are closed; unsaved work in them may be lost.",
        restart_do: "Restart AHL",
        backup: "Backing up apps and data …",
        restore: "Restoring apps and data …",
        cancel: "Cancel",
        closed: "The driver finds your graphics card, but not in AHL's sandbox: it lacks a device file (%s). Write it into ~/.config/ahl/gpu-devices, one a line, and start AHL again.",
        hidden: "Your graphics card is not found in AHL's sandbox (driver: %s).",
        old: "NVIDIA's driver %s is too old, AHL needs 570.86 or newer.",
        services: "the Android services did not start, see %s",
        again: "Android stopped working and was started again. The apps that were open are closed; unsaved work in them may be lost.",
        off: "Android stopped working several times in a short while and is off now. It starts again when you open an app.",
        not_started: "“%s” did not start, not at the second try either. If that happens again, restart AHL.",
    },
    Texts {
        language: "cs",
        failed: "AHL se nepodařilo spustit",
        allow: "Tento systém dovoluje sandboxy jen programům, které zná, a AHL v nich spouští každou aplikaci. Povolte to jednou; systém se zeptá na heslo.",
        allow_do: "Povolit",
        programs: "Chybí tyto programy: %s. Nainstalujte je ve správci softwaru a spusťte AHL znovu.",
        glibc: "Tento systém je pro AHL příliš starý nebo jiného druhu: AHL potřebuje glibc %s nebo novější.",
        vulkan: "Chybí grafický ovladač Vulkan. Nainstalujte ovladač své grafické karty (balíček Mesa: mesa-vulkan-drivers) a spusťte AHL znovu.",
        userns: "Uživatelské jmenné prostory jsou v tomto systému vypnuté; AHL je potřebuje pro sandboxy. Zapnutí v terminálu: %s",
        fuse: "FUSE v tomto systému není k dispozici; AHL ho potřebuje pro sdílené úložiště aplikací. Zapnutí v terminálu: %s",
        removed: "AHL je odebráno",
        removed_file: "Nyní můžete smazat soubor: %s",
        updated: "AHL bylo aktualizováno a před otevřením aplikace se musí restartovat. Otevřené aplikace se zavřou; neuložená práce v nich se může ztratit.",
        restart_do: "Restartovat AHL",
        backup: "Zálohují se aplikace a data …",
        restore: "Obnovují se aplikace a data …",
        cancel: "Zrušit",
        closed: "Ovladač najde vaši grafickou kartu, ale ne v sandboxu AHL: chybí mu soubor zařízení (%s). Zapište ho do ~/.config/ahl/gpu-devices, na každý řádek jeden, a spusťte AHL znovu.",
        hidden: "Grafická karta nebyla v sandboxu AHL nalezena (ovladač: %s).",
        old: "Ovladač NVIDIA %s je příliš starý, AHL potřebuje 570.86 nebo novější.",
        services: "Služby Androidu se nespustily. Podrobnosti jsou v souboru %s",
        again: "Android přestal fungovat a byl znovu spuštěn. Otevřené aplikace se zavřely; neuložená práce v nich se mohla ztratit.",
        off: "Android během krátké doby několikrát přestal fungovat a nyní je vypnutý. Znovu se spustí, až otevřete aplikaci.",
        not_started: "Aplikaci „%s“ se nepodařilo spustit ani na druhý pokus. Pokud se to stane znovu, restartujte AHL.",
    },
    Texts {
        language: "de",
        failed: "AHL konnte nicht starten",
        allow: "Dieses System erlaubt Sandboxes nur Programmen, die es kennt, und AHL führt jede App in einer aus. Einmal erlauben; das System fragt nach dem eigenen Passwort.",
        allow_do: "Erlauben",
        programs: "Diese Programme fehlen: %s. In der Software-Verwaltung installieren und AHL neu starten.",
        glibc: "Dieses System ist für AHL zu alt oder anderer Art: AHL braucht glibc %s oder neuer.",
        vulkan: "Es fehlt ein Vulkan-Grafiktreiber. Den Treiber der Grafikkarte installieren (Mesa: Paket mesa-vulkan-drivers) und AHL neu starten.",
        userns: "User Namespaces sind auf diesem System ausgeschaltet; AHL braucht sie für seine Sandboxes. Einschalten im Terminal: %s",
        fuse: "FUSE ist auf diesem System nicht verfügbar; AHL braucht es für den gemeinsamen Speicher der Apps. Einschalten im Terminal: %s",
        removed: "AHL ist entfernt",
        removed_file: "Diese Datei kann jetzt gelöscht werden: %s",
        updated: "AHL wurde aktualisiert und muss neu starten, bevor es eine App öffnet. Die offenen Apps werden geschlossen; nicht gespeicherte Arbeit darin kann verloren gehen.",
        restart_do: "AHL neu starten",
        backup: "Apps und Daten werden gesichert …",
        restore: "Apps und Daten werden zurückgeholt …",
        cancel: "Abbrechen",
        closed: "Der Treiber findet die Grafikkarte, aber nicht in AHLs Sandbox: Ihm fehlt eine Gerätedatei (%s). Bitte in ~/.config/ahl/gpu-devices eintragen, eine je Zeile, und AHL neu starten.",
        hidden: "Die Karte wird in AHLs Sandbox nicht gefunden (Treiber: %s).",
        old: "Der NVIDIA-Treiber %s ist zu alt, nötig ab 570.86.",
        services: "Die Android-Dienste sind nicht gestartet. Einzelheiten stehen in %s",
        again: "Android reagierte nicht mehr und wurde neu gestartet. Die offenen Apps sind geschlossen; nicht gespeicherte Arbeit darin kann verloren sein.",
        off: "Android reagierte in kurzer Zeit mehrmals nicht mehr und ist jetzt aus. Beim Öffnen einer App startet es wieder.",
        not_started: "«%s» ist nicht gestartet, auch nicht beim zweiten Versuch. Falls das wieder passiert, hilft ein Neustart von AHL.",
    },
    Texts {
        language: "es",
        failed: "No se pudo iniciar AHL",
        allow: "Este sistema solo permite sandboxes a los programas que conoce, y AHL ejecuta cada app en una. Permítelo una vez; el sistema pide tu contraseña.",
        allow_do: "Permitir",
        programs: "Faltan estos programas: %s. Instálalos en el centro de software y vuelve a iniciar AHL.",
        glibc: "Este sistema es demasiado antiguo para AHL o de otro tipo: AHL necesita glibc %s o posterior.",
        vulkan: "Falta un controlador gráfico Vulkan. Instala el de tu tarjeta gráfica (paquete de Mesa: mesa-vulkan-drivers) y vuelve a iniciar AHL.",
        userns: "Los espacios de nombres de usuario están desactivados; AHL los necesita para sus sandboxes. Para activarlos, en un terminal: %s",
        fuse: "FUSE no está disponible en este sistema; AHL lo necesita para el almacenamiento compartido de las apps. Para activarlo, en un terminal: %s",
        removed: "AHL se ha quitado",
        removed_file: "Ya puedes borrar el archivo: %s",
        updated: "AHL se ha actualizado y debe reiniciarse antes de abrir una aplicación. Las aplicaciones abiertas se cierran; el trabajo sin guardar puede perderse.",
        restart_do: "Reiniciar AHL",
        backup: "Guardando las apps y los datos …",
        restore: "Restaurando las apps y los datos …",
        cancel: "Cancelar",
        closed: "El controlador encuentra tu tarjeta gráfica, pero no en el sandbox de AHL: le falta un archivo de dispositivo (%s). Escríbelo en ~/.config/ahl/gpu-devices, uno por línea, y vuelve a iniciar AHL.",
        hidden: "La tarjeta gráfica no se encuentra en el sandbox de AHL (controlador: %s).",
        old: "El controlador de NVIDIA %s es demasiado antiguo; AHL necesita el 570.86 o posterior.",
        services: "Los servicios de Android no se han iniciado. Los detalles están en %s",
        again: "Android dejó de funcionar y se ha reiniciado. Las aplicaciones que estaban abiertas se han cerrado; el trabajo sin guardar puede haberse perdido.",
        off: "Android ha dejado de funcionar varias veces en poco tiempo y ahora está apagado. Volverá a iniciarse cuando abras una aplicación.",
        not_started: "«%s» no se ha iniciado, tampoco al segundo intento. Si vuelve a ocurrir, reinicia AHL.",
    },
    Texts {
        language: "fr",
        failed: "AHL n'a pas pu démarrer",
        allow: "Ce système n'autorise les sandbox qu'aux programmes qu'il connaît, et AHL exécute chaque appli dans une sandbox. Autorisez-le une fois ; le système demande votre mot de passe.",
        allow_do: "Autoriser",
        programs: "Ces programmes manquent : %s. Installez-les avec le gestionnaire de logiciels et relancez AHL.",
        glibc: "Ce système est trop ancien pour AHL ou d'un autre type : AHL a besoin de glibc %s ou plus récent.",
        vulkan: "Il manque un pilote graphique Vulkan. Installez celui de votre carte graphique (paquet de Mesa : mesa-vulkan-drivers) et relancez AHL.",
        userns: "Les espaces de noms utilisateur sont désactivés ; AHL en a besoin pour ses sandbox. Pour les activer, dans un terminal : %s",
        fuse: "FUSE n'est pas disponible sur ce système ; AHL en a besoin pour le stockage partagé des applis. Pour l'activer, dans un terminal : %s",
        removed: "AHL est supprimé",
        removed_file: "Vous pouvez maintenant supprimer le fichier : %s",
        updated: "AHL a été mis à jour et doit redémarrer avant d'ouvrir une application. Les applications ouvertes seront fermées ; le travail non enregistré peut être perdu.",
        restart_do: "Redémarrer AHL",
        backup: "Sauvegarde des applis et des données …",
        restore: "Restauration des applis et des données …",
        cancel: "Annuler",
        closed: "Le pilote trouve votre carte graphique, mais pas dans le bac à sable d'AHL : il lui manque un fichier de périphérique (%s). Inscrivez-le dans ~/.config/ahl/gpu-devices, un par ligne, et relancez AHL.",
        hidden: "La carte graphique est introuvable dans le bac à sable d'AHL (pilote : %s).",
        old: "Le pilote NVIDIA %s est trop ancien, AHL a besoin du 570.86 ou plus récent.",
        services: "Les services Android n'ont pas démarré. Les détails sont dans %s",
        again: "Android a cessé de fonctionner et a été redémarré. Les applications ouvertes ont été fermées ; le travail non enregistré peut être perdu.",
        off: "Android a cessé de fonctionner plusieurs fois en peu de temps et est maintenant arrêté. Il redémarrera quand vous ouvrirez une application.",
        not_started: "« %s » n'a pas démarré, même à la deuxième tentative. Si cela se reproduit, redémarrez AHL.",
    },
    Texts {
        language: "it",
        failed: "Impossibile avviare AHL",
        allow: "Questo sistema consente le sandbox solo ai programmi che conosce, e AHL esegue ogni app in una sandbox. Consentilo una volta; il sistema chiede la password.",
        allow_do: "Consenti",
        programs: "Mancano questi programmi: %s. Installali dal centro software e riavvia AHL.",
        glibc: "Questo sistema è troppo vecchio per AHL o di altro tipo: AHL richiede glibc %s o successiva.",
        vulkan: "Manca un driver grafico Vulkan. Installa quello della tua scheda grafica (pacchetto Mesa: mesa-vulkan-drivers) e riavvia AHL.",
        userns: "Gli spazi dei nomi utente sono disattivati; AHL ne ha bisogno per le sandbox. Per attivarli, in un terminale: %s",
        fuse: "FUSE non è disponibile su questo sistema; AHL ne ha bisogno per la memoria condivisa delle app. Per attivarlo, in un terminale: %s",
        removed: "AHL è stato rimosso",
        removed_file: "Ora puoi eliminare il file: %s",
        updated: "AHL è stato aggiornato e deve riavviarsi prima di aprire un'app. Le app aperte vengono chiuse; il lavoro non salvato può andare perso.",
        restart_do: "Riavvia AHL",
        backup: "Backup di app e dati …",
        restore: "Ripristino di app e dati …",
        cancel: "Annulla",
        closed: "Il driver trova la tua scheda grafica, ma non nella sandbox di AHL: gli manca un file di dispositivo (%s). Scrivilo in ~/.config/ahl/gpu-devices, uno per riga, e riavvia AHL.",
        hidden: "La scheda grafica non viene trovata nella sandbox di AHL (driver: %s).",
        old: "Il driver NVIDIA %s è troppo vecchio, AHL richiede il 570.86 o successivo.",
        services: "I servizi di Android non si sono avviati. I dettagli sono in %s",
        again: "Android ha smesso di funzionare ed è stato riavviato. Le app aperte sono state chiuse; il lavoro non salvato potrebbe essere andato perso.",
        off: "Android ha smesso di funzionare più volte in poco tempo e ora è spento. Si riavvierà quando aprirai un'app.",
        not_started: "«%s» non si è avviata, nemmeno al secondo tentativo. Se succede di nuovo, riavvia AHL.",
    },
    Texts {
        language: "ja",
        failed: "AHL を起動できませんでした",
        allow: "このシステムは登録されたプログラムにのみサンドボックスを許可します。AHL は各アプリをサンドボックスで実行します。一度だけ許可してください。パスワードの入力が求められます。",
        allow_do: "許可",
        programs: "次のプログラムがありません: %s。ソフトウェアセンターでインストールし、AHL をもう一度起動してください。",
        glibc: "このシステムは古いか、種類が異なります。AHL には glibc %s 以降が必要です。",
        vulkan: "Vulkan グラフィックドライバーがありません。グラフィックカード用のドライバー (Mesa: mesa-vulkan-drivers) をインストールし、AHL をもう一度起動してください。",
        userns: "ユーザー名前空間が無効です。AHL のサンドボックスに必要です。端末で有効にするには: %s",
        fuse: "このシステムでは FUSE を利用できません。AHL のアプリの共有ストレージに必要です。端末で有効にするには: %s",
        removed: "AHL を削除しました",
        removed_file: "次のファイルを削除できます: %s",
        updated: "AHL が更新されました。アプリを開く前に AHL の再起動が必要です。開いているアプリは閉じられ、保存していない作業は失われることがあります。",
        restart_do: "AHL を再起動",
        backup: "アプリとデータをバックアップしています…",
        restore: "アプリとデータを復元しています…",
        cancel: "キャンセル",
        closed: "ドライバーはグラフィックカードを検出しますが、AHL のサンドボックス内では検出できません。デバイスファイル (%s) が不足しています。~/.config/ahl/gpu-devices に 1 行に 1 つずつ書き、AHL をもう一度起動してください。",
        hidden: "AHL のサンドボックス内でグラフィックカードが見つかりません (ドライバー: %s)。",
        old: "NVIDIA ドライバー %s は古すぎます。AHL には 570.86 以降が必要です。",
        services: "Android のサービスが起動しませんでした。詳細: %s",
        again: "Android が動作を停止したため、再起動しました。開いていたアプリは閉じられ、保存していない作業は失われた可能性があります。",
        off: "Android が短時間に何度も動作を停止したため、現在は終了しています。アプリを開くと再び起動します。",
        not_started: "「%s」を起動できませんでした。2 回試しても起動しませんでした。また起こる場合は AHL を再起動してください。",
    },
    Texts {
        language: "nl",
        failed: "AHL kon niet starten",
        allow: "Dit systeem staat sandboxes alleen toe aan programma's die het kent, en AHL voert elke app in een sandbox uit. Sta het één keer toe; het systeem vraagt om je wachtwoord.",
        allow_do: "Toestaan",
        programs: "Deze programma's ontbreken: %s. Installeer ze via het softwarecentrum en start AHL opnieuw.",
        glibc: "Dit systeem is te oud voor AHL of van een andere soort: AHL heeft glibc %s of nieuwer nodig.",
        vulkan: "Er is geen Vulkan-stuurprogramma. Installeer dat van je grafische kaart (Mesa-pakket: mesa-vulkan-drivers) en start AHL opnieuw.",
        userns: "Gebruikersnaamruimten zijn uitgeschakeld; AHL heeft ze nodig voor zijn sandboxes. Inschakelen in een terminal: %s",
        fuse: "FUSE is niet beschikbaar op dit systeem; AHL heeft het nodig voor de gedeelde opslag van de apps. Inschakelen in een terminal: %s",
        removed: "AHL is verwijderd",
        removed_file: "Je kunt dit bestand nu verwijderen: %s",
        updated: "AHL is bijgewerkt en moet opnieuw starten voordat het een app opent. De geopende apps worden gesloten; niet-opgeslagen werk kan verloren gaan.",
        restart_do: "AHL opnieuw starten",
        backup: "Back-up van apps en gegevens …",
        restore: "Apps en gegevens worden teruggezet …",
        cancel: "Annuleren",
        closed: "Het stuurprogramma vindt je grafische kaart, maar niet in de sandbox van AHL: er ontbreekt een apparaatbestand (%s). Zet het in ~/.config/ahl/gpu-devices, één per regel, en start AHL opnieuw.",
        hidden: "De grafische kaart wordt in de sandbox van AHL niet gevonden (stuurprogramma: %s).",
        old: "Het NVIDIA-stuurprogramma %s is te oud, AHL heeft 570.86 of nieuwer nodig.",
        services: "De Android-diensten zijn niet gestart. De details staan in %s",
        again: "Android werkte niet meer en is opnieuw gestart. De geopende apps zijn gesloten; niet-opgeslagen werk kan verloren zijn.",
        off: "Android werkte in korte tijd meerdere keren niet meer en is nu uit. Het start weer wanneer je een app opent.",
        not_started: "‘%s’ is niet gestart, ook niet bij de tweede poging. Start AHL opnieuw als dit weer gebeurt.",
    },
    Texts {
        language: "pl",
        failed: "Nie udało się uruchomić AHL",
        allow: "Ten system pozwala tworzyć piaskownice tylko znanym programom, a AHL uruchamia w nich każdą aplikację. Zezwól na to raz; system zapyta o hasło.",
        allow_do: "Zezwól",
        programs: "Brakuje programów: %s. Zainstaluj je w centrum oprogramowania i uruchom AHL ponownie.",
        glibc: "Ten system jest za stary dla AHL lub innego rodzaju: AHL wymaga glibc %s lub nowszego.",
        vulkan: "Brakuje sterownika graficznego Vulkan. Zainstaluj sterownik swojej karty (pakiet Mesa: mesa-vulkan-drivers) i uruchom AHL ponownie.",
        userns: "Przestrzenie nazw użytkownika są wyłączone; AHL potrzebuje ich do piaskownic. Aby je włączyć, w terminalu: %s",
        fuse: "FUSE nie jest dostępny w tym systemie; AHL potrzebuje go do pamięci współdzielonej aplikacji. Aby go włączyć, w terminalu: %s",
        removed: "AHL został usunięty",
        removed_file: "Możesz teraz usunąć plik: %s",
        updated: "AHL zostało zaktualizowane i musi uruchomić się ponownie, zanim otworzy aplikację. Otwarte aplikacje zostaną zamknięte; niezapisana praca może zostać utracona.",
        restart_do: "Uruchom AHL ponownie",
        backup: "Tworzenie kopii aplikacji i danych …",
        restore: "Przywracanie aplikacji i danych …",
        cancel: "Anuluj",
        closed: "Sterownik znajduje kartę graficzną, ale nie w piaskownicy AHL: brakuje mu pliku urządzenia (%s). Wpisz go do ~/.config/ahl/gpu-devices, po jednym w wierszu, i uruchom AHL ponownie.",
        hidden: "Nie znaleziono karty graficznej w piaskownicy AHL (sterownik: %s).",
        old: "Sterownik NVIDIA %s jest za stary, AHL wymaga wersji 570.86 lub nowszej.",
        services: "Usługi Androida nie uruchomiły się. Szczegóły są w pliku %s",
        again: "Android przestał działać i został uruchomiony ponownie. Otwarte aplikacje zostały zamknięte; niezapisana praca mogła zostać utracona.",
        off: "Android w krótkim czasie kilka razy przestał działać i jest teraz wyłączony. Uruchomi się ponownie, gdy otworzysz aplikację.",
        not_started: "Aplikacja „%s” nie uruchomiła się, także za drugim razem. Jeśli to się powtórzy, uruchom AHL ponownie.",
    },
    Texts {
        language: "pt",
        failed: "Não foi possível iniciar o AHL",
        allow: "Este sistema só permite sandboxes a programas que conhece, e o AHL executa cada app em uma. Permita uma vez; o sistema pede sua senha.",
        allow_do: "Permitir",
        programs: "Faltam estes programas: %s. Instale-os na central de programas e inicie o AHL novamente.",
        glibc: "Este sistema é antigo demais para o AHL ou de outro tipo: o AHL precisa da glibc %s ou mais nova.",
        vulkan: "Falta um driver gráfico Vulkan. Instale o da sua placa de vídeo (pacote do Mesa: mesa-vulkan-drivers) e inicie o AHL novamente.",
        userns: "Os namespaces de usuário estão desativados; o AHL precisa deles para suas sandboxes. Para ativá-los, em um terminal: %s",
        fuse: "O FUSE não está disponível neste sistema; o AHL precisa dele para o armazenamento compartilhado dos apps. Para ativá-lo, em um terminal: %s",
        removed: "O AHL foi removido",
        removed_file: "Agora você pode excluir o arquivo: %s",
        updated: "O AHL foi atualizado e precisa reiniciar antes de abrir um aplicativo. Os aplicativos abertos serão fechados; o trabalho não salvo pode ser perdido.",
        restart_do: "Reiniciar o AHL",
        backup: "Fazendo backup dos apps e dados …",
        restore: "Restaurando os apps e dados …",
        cancel: "Cancelar",
        closed: "O driver encontra sua placa de vídeo, mas não na sandbox do AHL: falta um arquivo de dispositivo (%s). Escreva-o em ~/.config/ahl/gpu-devices, um por linha, e inicie o AHL novamente.",
        hidden: "A placa de vídeo não é encontrada na sandbox do AHL (driver: %s).",
        old: "O driver NVIDIA %s é antigo demais, o AHL precisa do 570.86 ou mais recente.",
        services: "Os serviços do Android não foram iniciados. Os detalhes estão em %s",
        again: "O Android parou de funcionar e foi reiniciado. Os aplicativos abertos foram fechados; o trabalho não salvo pode ter sido perdido.",
        off: "O Android parou de funcionar várias vezes em pouco tempo e agora está desligado. Ele volta a iniciar quando você abrir um aplicativo.",
        not_started: "“%s” não iniciou, nem na segunda tentativa. Se isso acontecer de novo, reinicie o AHL.",
    },
    Texts {
        language: "ru",
        failed: "Не удалось запустить AHL",
        allow: "Эта система разрешает песочницы только известным ей программам, а AHL запускает в них каждое приложение. Разрешите один раз; система спросит пароль.",
        allow_do: "Разрешить",
        programs: "Не хватает программ: %s. Установите их в центре приложений и запустите AHL снова.",
        glibc: "Эта система слишком старая для AHL или другого вида: AHL нужна glibc %s или новее.",
        vulkan: "Нет графического драйвера Vulkan. Установите драйвер вашей видеокарты (пакет Mesa: mesa-vulkan-drivers) и запустите AHL снова.",
        userns: "Пользовательские пространства имён отключены; они нужны AHL для песочниц. Включить в терминале: %s",
        fuse: "FUSE недоступен в этой системе; он нужен AHL для общего хранилища приложений. Включить в терминале: %s",
        removed: "AHL удалён",
        removed_file: "Теперь можно удалить файл: %s",
        updated: "AHL обновлён и должен перезапуститься, прежде чем открыть приложение. Открытые приложения будут закрыты; несохранённая работа может быть потеряна.",
        restart_do: "Перезапустить AHL",
        backup: "Копирование приложений и данных …",
        restore: "Восстановление приложений и данных …",
        cancel: "Отмена",
        closed: "Драйвер находит вашу видеокарту, но не в песочнице AHL: ему не хватает файла устройства (%s). Впишите его в ~/.config/ahl/gpu-devices, по одному в строке, и запустите AHL снова.",
        hidden: "Видеокарта не найдена в песочнице AHL (драйвер: %s).",
        old: "Драйвер NVIDIA %s слишком старый, AHL нужен 570.86 или новее.",
        services: "Службы Android не запустились. Подробности в файле %s",
        again: "Android перестал работать и был запущен заново. Открытые приложения закрыты; несохранённая работа могла быть потеряна.",
        off: "Android несколько раз за короткое время перестал работать и сейчас выключен. Он запустится снова, когда вы откроете приложение.",
        not_started: "Приложение «%s» не запустилось, в том числе со второй попытки. Если это повторится, перезапустите AHL.",
    },
    Texts {
        language: "uk",
        failed: "Не вдалося запустити AHL",
        allow: "Ця система дозволяє пісочниці лише відомим їй програмам, а AHL запускає в них кожен застосунок. Дозвольте один раз; система запитає пароль.",
        allow_do: "Дозволити",
        programs: "Бракує програм: %s. Установіть їх у центрі програм і запустіть AHL знову.",
        glibc: "Ця система застара для AHL або іншого виду: AHL потрібна glibc %s або новіша.",
        vulkan: "Немає графічного драйвера Vulkan. Установіть драйвер вашої відеокарти (пакет Mesa: mesa-vulkan-drivers) і запустіть AHL знову.",
        userns: "Простори імен користувача вимкнено; вони потрібні AHL для пісочниць. Увімкнути в терміналі: %s",
        fuse: "FUSE недоступний у цій системі; він потрібен AHL для спільного сховища застосунків. Увімкнути в терміналі: %s",
        removed: "AHL видалено",
        removed_file: "Тепер можна видалити файл: %s",
        updated: "AHL оновлено, і він має перезапуститися, перш ніж відкрити застосунок. Відкриті застосунки буде закрито; незбережену роботу може бути втрачено.",
        restart_do: "Перезапустити AHL",
        backup: "Копіювання застосунків і даних …",
        restore: "Відновлення застосунків і даних …",
        cancel: "Скасувати",
        closed: "Драйвер знаходить вашу відеокарту, але не в пісочниці AHL: йому бракує файлу пристрою (%s). Впишіть його в ~/.config/ahl/gpu-devices, по одному в рядку, і запустіть AHL знову.",
        hidden: "Відеокарту не знайдено в пісочниці AHL (драйвер: %s).",
        old: "Драйвер NVIDIA %s застарий, AHL потребує 570.86 або новішого.",
        services: "Служби Android не запустилися. Подробиці у файлі %s",
        again: "Android перестав працювати, і його запущено знову. Відкриті застосунки закрито; незбережену роботу могло бути втрачено.",
        off: "Android кілька разів за короткий час перестав працювати і зараз вимкнений. Він запуститься знову, коли ви відкриєте застосунок.",
        not_started: "Застосунок «%s» не запустився, навіть з другої спроби. Якщо це повториться, перезапустіть AHL.",
    },
    Texts {
        language: "zh",
        failed: "无法启动 AHL",
        allow: "此系统只允许已知程序创建沙盒,而 AHL 在沙盒中运行每个应用。请允许一次;系统会要求输入密码。",
        allow_do: "允许",
        programs: "缺少以下程序:%s。请在软件中心安装后重新启动 AHL。",
        glibc: "此系统过旧或类型不同:AHL 需要 glibc %s 或更新版本。",
        vulkan: "没有 Vulkan 图形驱动。请安装显卡的驱动(Mesa 软件包:mesa-vulkan-drivers),然后重新启动 AHL。",
        userns: "此系统已关闭用户命名空间;AHL 的沙盒需要它。在终端中开启:%s",
        fuse: "此系统无法使用 FUSE;AHL 需要它来提供应用的共享存储。在终端中开启:%s",
        removed: "AHL 已移除",
        removed_file: "现在可以删除此文件:%s",
        updated: "AHL 已更新，需要重新启动后才能打开应用。已打开的应用将被关闭，其中未保存的内容可能会丢失。",
        restart_do: "重新启动 AHL",
        backup: "正在备份应用和数据…",
        restore: "正在恢复应用和数据…",
        cancel: "取消",
        closed: "驱动能找到您的显卡,但在 AHL 的沙盒中找不到:缺少设备文件(%s)。请将其写入 ~/.config/ahl/gpu-devices,每行一个,然后重新启动 AHL。",
        hidden: "在 AHL 的沙盒中找不到显卡(驱动:%s)。",
        old: "NVIDIA 驱动 %s 过旧,AHL 需要 570.86 或更高版本。",
        services: "Android 服务未能启动。详情见 %s",
        again: "Android 停止了运行，现已重新启动。之前打开的应用已关闭，其中未保存的内容可能已丢失。",
        off: "Android 在短时间内多次停止运行，现已关闭。打开应用时会重新启动。",
        not_started: "“%s”未能启动，第二次尝试也没有成功。如果再次发生，请重新启动 AHL。",
    },
];

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_desktops_language() {
        for (locale, languages, want) in [
            ("", "", "Cancel"),
            ("C.UTF-8", "de", "Cancel"),
            ("POSIX", "de", "Cancel"),
            ("de_DE.UTF-8", "", "Abbrechen"),
            ("de", "", "Abbrechen"),
            ("en_US.UTF-8", "fr_CH:de", "Annuler"),
            ("en_US.UTF-8", "tr:it", "Annulla"),
            ("de_DE.UTF-8", "tr", "Abbrechen"),
            ("de_DE.UTF-8", "en:de", "Cancel"),
            ("tr_TR.UTF-8", "", "Cancel"),
            ("den_XX", "", "Cancel"),
            ("zh_CN.UTF-8", "", "取消"),
            ("zh", "", "取消"),
            ("zh_TW.UTF-8", "", "Cancel"),
            ("uk_UA@x", "", "Скасувати"),
        ] {
            assert_eq!(of(locale, languages).cancel, want, "{locale} {languages}");
        }
    }

    #[test]
    fn each_value_has_its_place() {
        for t in ALL {
            for text in [t.programs, t.glibc, t.userns, t.fuse, t.removed_file, t.closed, t.hidden, t.old, t.services, t.not_started] {
                assert_eq!(text.matches("%s").count(), 1, "{}: {text}", t.language);
            }
            for text in [t.failed, t.allow, t.allow_do, t.vulkan, t.removed, t.updated, t.restart_do, t.backup, t.restore, t.cancel, t.again, t.off] {
                assert!(!text.is_empty() && !text.contains('%'), "{}: {text}", t.language);
            }
        }
        assert_eq!(with("%s startet", "100 %s"), "100 %s startet");
    }

    /// The word by which a German text addresses its reader. "Sie" for a thing begins a sentence and has a verb in the singular.
    fn address(text: &str) -> Option<&str> {
        const ASKED: &str = "Achte Aktualisiere Berühre Bestätige Bewahre Drücke Erlaube Gehe Gib Halte Installiere Klicke Lösche Nimm Öffne Probiere \
            Prüfe Schaffe Schalte Schreibe Sei Starte Tippe Trage Versuche Wähle Warte Ziehe";
        const YOU: &str = "du dich dir dein deine deinem deinen deiner deines euch euer eure eurem euren eurer eures";
        let mut words = text.split(|c: char| !c.is_alphabetic()).filter(|w| !w.is_empty()).peekable();
        while let Some(w) = words.next() {
            let before = &text[..w.as_ptr() as usize - text.as_ptr() as usize];
            let before = before.trim_end_matches(|c: char| c.is_whitespace() || "„«\"(".contains(c));
            let begins = before.is_empty() || before.ends_with(['.', '!', '?', ':', '…']);
            let small = w.to_lowercase();
            let found = match w {
                "Sie" => !begins || words.peek().is_some_and(|v| v.ends_with("en") || *v == "sind"),
                "Ihr" | "Ihre" | "Ihrem" | "Ihren" | "Ihrer" | "Ihres" | "Ihnen" => true,
                _ => begins && ASKED.split_whitespace().any(|a| a == w),
            };
            if found || YOU.split(' ').any(|y| y == small) {
                return Some(w);
            }
        }
        None
    }

    /// The German of the messages, of AHL's own apps and of AHL Settings (its folder as for make-ahl: AHL_SETTINGS, or beside this one).
    #[test]
    fn german_addresses_nobody() {
        for (text, word) in [
            ("Bitte prüfen Sie es", "Sie"),
            ("Sie können es löschen", "Sie"),
            ("Fertig. Ihre Apps", "Ihre"),
            ("was es über Sie weiss", "Sie"),
            ("mit deinem Passwort", "deinem"),
            ("Fehlt: Trage es ein", "Trage"),
            ("„Du", "Du"),
        ] {
            assert_eq!(address(text), Some(word), "{text}");
        }
        for text in
            ["Datei sicher aufbewahren: Sie enthält alle Daten.", "Apps und ihre Daten; sie bleiben", "Bitte warten", "Ihm fehlt eine Datei", "Suche läuft…"]
        {
            assert_eq!(address(text), None, "{text}");
        }
        let german = ALL.iter().find(|t| t.language == "de").unwrap();
        let shown = format!("{german:?}"); // each text in quotes: one added later is among them
        let mut texts: Vec<(String, String)> = shown.split('"').skip(1).step_by(2).map(|t| ("texts.rs".into(), t.into())).collect();
        let tree = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
        let settings = env::var_os("AHL_SETTINGS").map_or_else(|| tree.join("../settings"), Into::into).join("app/src/main/res");
        let own = tree.join("aosp/vendor/ahl");
        let mut files = vec![own.join("desktopfiles/res/values-de/ahl_strings.xml"), own.join("overlay/frameworks/base/core/res/res/values-de/strings.xml")];
        if settings.is_dir() {
            files.extend(["values-de", "values-de-rCH"].map(|d| settings.join(d).join("strings.xml")));
        } else {
            eprintln!("{} is not there: AHL Settings' texts are not looked at", settings.display());
        }
        for f in files {
            let xml = std::fs::read_to_string(&f).unwrap_or_else(|e| panic!("{}: {e}", f.display())).replace("\\n", "\n");
            let elements: String = xml.split("-->").filter_map(|p| p.split("<!--").next()).collect();
            texts.extend(elements.split('>').filter_map(|p| p.split('<').next()).map(|t| (f.display().to_string(), t.to_owned())));
        }
        let found: Vec<String> = texts.iter().filter_map(|(f, t)| Some(format!("{f}: \"{}\" in: {t}", address(t)?))).collect();
        assert!(found.is_empty(), "{}", found.join("\n"));
    }
}
