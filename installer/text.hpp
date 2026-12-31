// All words of the setup in Logic's ten languages. The first one is that of Windows. {} takes a name, a version or a number.
#pragma once
#include <windows.h>
#include <string>
struct Words { const wchar_t *drop, *over, *dropText, *pickFile, *pickFolder, *look, *again, *found, *foundText, *install, *language, *place, *change, *space, *desktop, *projects, *copy, *copyMore, *compare, *compareMore, *windows, *windowsMore, *last, *lastMore, *cancel, *done, *doneDesktop, *doneMenu, *open, *notLogic, *notLogicMore, *damaged, *damagedMore, *version, *versionMore, *full, *fullMore, *inUse, *inUseMore, *noWrite, *noWriteMore, *tooDeep, *noLinks, *noRead, *noReadMore, *remove, *removeMore, *removeYes, *removed, *removedMore, *keep, *removing, *removingMore, *carried; };
struct SetupLanguage { const wchar_t *locale, *logic, *name; bool comma; const wchar_t* percent; const Words* words; };
inline const Words kWords_de = {
	L"Zieh dein Logic Pro hier rein", // drop
	L"Loslassen, den Rest mache ich", // over
	L"DMG, App oder ein Ordner, in dem Logic liegt. Einfach irgendwo in dieses Fenster fallen lassen.", // dropText
	L"Datei auswählen", // pickFile
	L"Ordner auswählen", // pickFolder
	L"Ich schaue kurz hinein …", // look
	L"Nochmal versuchen", // again
	L"Logic Pro {} gefunden", // found
	L"In „{}“. Die Version passt. Deine Datei bleibt, wie sie ist.", // foundText
	L"Installieren", // install
	L"Sprache", // language
	L"Speicherort", // place
	L"Ändern", // change
	L"Platzbedarf", // space
	L"Symbol auf dem Desktop", // desktop
	L"Projekte per Doppelklick öffnen", // projects
	L"Logic Pro wird kopiert", // copy
	L"Aus „{}“", // copyMore
	L"Dateien werden verglichen", // compare
	L"Damit nichts fehlt und nichts beschädigt ist", // compareMore
	L"Alles für Windows wird eingerichtet", // windows
	L"Klang, Grafik und Plug-ins", // windowsMore
	L"Letzte Handgriffe", // last
	L"Startmenü und Projektdateien", // lastMore
	L"Abbrechen", // cancel
	L"Logic Pro ist startklar", // done
	L"Du findest es im Startmenü und auf dem Desktop. Der Installer wird nicht mehr gebraucht.", // doneDesktop
	L"Du findest es im Startmenü. Der Installer wird nicht mehr gebraucht.", // doneMenu
	L"Logic Pro öffnen", // open
	L"Darin ist kein Logic Pro", // notLogic
	L"In „{}“ liegt keine Logic-App. Auf dem Mac findest du sie im Ordner „Programme“.", // notLogicMore
	L"Diese Kopie ist nicht vollständig", // damaged
	L"Mindestens eine Datei fehlt oder ist beschädigt. Kopiere Logic Pro noch einmal vom Mac und versuch es dann erneut.", // damagedMore
	L"Version {} passt nicht", // version
	L"Unterstützt wird Logic Pro 13.0. Diese Version findest du auf dem Mac im App Store.", // versionMore
	L"Hier ist zu wenig Platz", // full
	L"Logic Pro braucht {} GB. Schaff etwas Platz oder wähle einen anderen Speicherort.", // fullMore
	L"Logic Pro ist noch offen", // inUse
	L"Speichere dein Projekt und beende Logic Pro. Danach geht es hier weiter.", // inUseMore
	L"Hier darf ich nicht schreiben", // noWrite
	L"„{}“ lässt sich nicht beschreiben. Wähle einen anderen Speicherort.", // noWriteMore
	L"„{}“ liegt zu tief verschachtelt. Wähle einen Ordner mit kürzerem Pfad.", // tooDeep
	L"„{}“ liegt auf einem Laufwerk, das Logic nicht aufnehmen kann. Wähle ein eingebautes Laufwerk mit dem Dateisystem NTFS.", // noLinks
	L"Das lässt sich nicht lesen", // noRead
	L"„{}“ ist nicht erreichbar oder beschädigt. Prüfe das Laufwerk oder kopiere die Datei noch einmal.", // noReadMore
	L"Logic Pro entfernen?", // remove
	L"Programm, Verknüpfungen, Einstellungen und geladene Sounds werden gelöscht. Deine Projekte bleiben im Musikordner.", // removeMore
	L"Entfernen", // removeYes
	L"Logic Pro ist entfernt", // removed
	L"Deine Projekte liegen weiter im Musikordner.", // removedMore
	L"Sounds und Einstellungen behalten", // keep
	L"Logic Pro wird entfernt", // removing
	L"Deine Projekte bleiben unberührt", // removingMore
	L"Alles ist schon dabei. Ein Klick genügt.", // carried
};
inline const Words kWords_en = {
	L"Drop your Logic Pro here", // drop
	L"Let go, I’ll do the rest", // over
	L"A DMG, the app, or a folder with Logic in it. Just drop it anywhere in this window.", // dropText
	L"Choose file", // pickFile
	L"Choose folder", // pickFolder
	L"Taking a quick look …", // look
	L"Try again", // again
	L"Logic Pro {} found", // found
	L"In “{}”. This version works. Your file stays exactly as it is.", // foundText
	L"Install", // install
	L"Language", // language
	L"Location", // place
	L"Change", // change
	L"Space needed", // space
	L"Icon on the desktop", // desktop
	L"Open projects with a double-click", // projects
	L"Copying Logic Pro", // copy
	L"From “{}”", // copyMore
	L"Comparing files", // compare
	L"So nothing is missing or damaged", // compareMore
	L"Setting everything up for Windows", // windows
	L"Sound, graphics and plug-ins", // windowsMore
	L"Finishing touches", // last
	L"Start menu and project files", // lastMore
	L"Cancel", // cancel
	L"Logic Pro is ready to go", // done
	L"You’ll find it in the Start menu and on the desktop. You no longer need the installer.", // doneDesktop
	L"You’ll find it in the Start menu. You no longer need the installer.", // doneMenu
	L"Open Logic Pro", // open
	L"There’s no Logic Pro in here", // notLogic
	L"“{}” doesn’t contain the Logic app. On your Mac, it’s in the Applications folder.", // notLogicMore
	L"This copy isn’t complete", // damaged
	L"At least one file is missing or damaged. Copy Logic Pro from your Mac again, then retry.", // damagedMore
	L"Version {} won’t work", // version
	L"Logic Pro 13.0 is supported. You’ll find this version in the App Store on your Mac.", // versionMore
	L"Not enough space here", // full
	L"Logic Pro needs {} GB. Free up some space or choose another location.", // fullMore
	L"Logic Pro is still open", // inUse
	L"Save your project and quit Logic Pro. Then you can continue here.", // inUseMore
	L"I can’t write here", // noWrite
	L"“{}” can’t be written to. Choose another location.", // noWriteMore
	L"“{}” is nested too deeply. Choose a folder with a shorter path.", // tooDeep
	L"“{}” is on a drive that cannot hold Logic. Choose a built-in drive with the NTFS file system.", // noLinks
	L"This can’t be read", // noRead
	L"“{}” is unavailable or damaged. Check the drive or copy the file again.", // noReadMore
	L"Remove Logic Pro?", // remove
	L"The program, shortcuts, settings and downloaded sounds will be deleted. Your projects stay in your Music folder.", // removeMore
	L"Remove", // removeYes
	L"Logic Pro has been removed", // removed
	L"Your projects are still in your Music folder.", // removedMore
	L"Keep sounds and settings", // keep
	L"Removing Logic Pro", // removing
	L"Your projects are not touched", // removingMore
	L"Everything is already included. One click is all it takes.", // carried
};
inline const Words kWords_es = {
	L"Arrastra aquí tu Logic Pro", // drop
	L"Suelta, yo hago el resto", // over
	L"Un DMG, la app o una carpeta que contenga Logic. Suéltalo en cualquier parte de esta ventana.", // dropText
	L"Elegir archivo", // pickFile
	L"Elegir carpeta", // pickFolder
	L"Echo un vistazo …", // look
	L"Intentar de nuevo", // again
	L"Logic Pro {} encontrado", // found
	L"En «{}». La versión es compatible. Tu archivo se queda como está.", // foundText
	L"Instalar", // install
	L"Idioma", // language
	L"Ubicación", // place
	L"Cambiar", // change
	L"Espacio necesario", // space
	L"Icono en el escritorio", // desktop
	L"Abrir proyectos con doble clic", // projects
	L"Copiando Logic Pro", // copy
	L"Desde «{}»", // copyMore
	L"Comparando archivos", // compare
	L"Para que no falte nada ni haya nada dañado", // compareMore
	L"Preparando todo para Windows", // windows
	L"Sonido, gráficos y plug-ins", // windowsMore
	L"Últimos retoques", // last
	L"Menú Inicio y archivos de proyecto", // lastMore
	L"Cancelar", // cancel
	L"Logic Pro está listo", // done
	L"Lo encontrarás en el menú Inicio y en el escritorio. Ya no necesitas el instalador.", // doneDesktop
	L"Lo encontrarás en el menú Inicio. Ya no necesitas el instalador.", // doneMenu
	L"Abrir Logic Pro", // open
	L"Aquí no hay ningún Logic Pro", // notLogic
	L"«{}» no contiene la app Logic. En el Mac está en la carpeta Aplicaciones.", // notLogicMore
	L"Esta copia no está completa", // damaged
	L"Falta al menos un archivo o está dañado. Vuelve a copiar Logic Pro desde el Mac e inténtalo otra vez.", // damagedMore
	L"La versión {} no es compatible", // version
	L"Se admite Logic Pro 13.0. Encontrarás esta versión en el App Store del Mac.", // versionMore
	L"Aquí falta espacio", // full
	L"Logic Pro necesita {} GB. Libera espacio o elige otra ubicación.", // fullMore
	L"Logic Pro sigue abierto", // inUse
	L"Guarda tu proyecto y cierra Logic Pro. Después podrás continuar aquí.", // inUseMore
	L"Aquí no puedo escribir", // noWrite
	L"No se puede escribir en «{}». Elige otra ubicación.", // noWriteMore
	L"«{}» está en una ruta demasiado larga. Elige una carpeta con una ruta más corta.", // tooDeep
	L"«{}» está en una unidad que no puede alojar Logic. Elige una unidad interna con el sistema de archivos NTFS.", // noLinks
	L"No se puede leer", // noRead
	L"«{}» no está disponible o está dañado. Comprueba la unidad o vuelve a copiar el archivo.", // noReadMore
	L"¿Eliminar Logic Pro?", // remove
	L"Se eliminarán el programa, los accesos directos, los ajustes y los sonidos descargados. Tus proyectos se quedan en la carpeta Música.", // removeMore
	L"Eliminar", // removeYes
	L"Logic Pro se ha eliminado", // removed
	L"Tus proyectos siguen en la carpeta Música.", // removedMore
	L"Conservar sonidos y ajustes", // keep
	L"Eliminando Logic Pro", // removing
	L"Tus proyectos no se tocan", // removingMore
	L"Ya está todo incluido. Basta con un clic.", // carried
};
inline const Words kWords_fr = {
	L"Glisse ton Logic Pro ici", // drop
	L"Lâche, je m’occupe du reste", // over
	L"Un DMG, l’app ou un dossier qui contient Logic. Dépose-le n’importe où dans cette fenêtre.", // dropText
	L"Choisir un fichier", // pickFile
	L"Choisir un dossier", // pickFolder
	L"Je regarde à l’intérieur …", // look
	L"Réessayer", // again
	L"Logic Pro {} trouvé", // found
	L"Dans « {} ». La version convient. Ton fichier reste tel quel.", // foundText
	L"Installer", // install
	L"Langue", // language
	L"Emplacement", // place
	L"Modifier", // change
	L"Espace nécessaire", // space
	L"Icône sur le bureau", // desktop
	L"Ouvrir les projets par double-clic", // projects
	L"Copie de Logic Pro", // copy
	L"Depuis « {} »", // copyMore
	L"Comparaison des fichiers", // compare
	L"Pour que rien ne manque et que rien ne soit endommagé", // compareMore
	L"Préparation pour Windows", // windows
	L"Son, graphismes et modules", // windowsMore
	L"Dernières finitions", // last
	L"Menu Démarrer et fichiers de projet", // lastMore
	L"Annuler", // cancel
	L"Logic Pro est prêt", // done
	L"Tu le trouveras dans le menu Démarrer et sur le bureau. Tu n’as plus besoin de l’installateur.", // doneDesktop
	L"Tu le trouveras dans le menu Démarrer. Tu n’as plus besoin de l’installateur.", // doneMenu
	L"Ouvrir Logic Pro", // open
	L"Pas de Logic Pro ici", // notLogic
	L"« {} » ne contient pas l’app Logic. Sur le Mac, elle est dans le dossier Applications.", // notLogicMore
	L"Cette copie est incomplète", // damaged
	L"Au moins un fichier manque ou est endommagé. Copie de nouveau Logic Pro depuis le Mac, puis réessaie.", // damagedMore
	L"La version {} ne convient pas", // version
	L"Logic Pro 13.0 est pris en charge. Tu trouveras cette version dans l’App Store du Mac.", // versionMore
	L"Pas assez d’espace ici", // full
	L"Logic Pro a besoin de {} Go. Libère de l’espace ou choisis un autre emplacement.", // fullMore
	L"Logic Pro est encore ouvert", // inUse
	L"Enregistre ton projet et quitte Logic Pro. Tu pourras ensuite continuer ici.", // inUseMore
	L"Impossible d’écrire ici", // noWrite
	L"Impossible d’écrire dans « {} ». Choisis un autre emplacement.", // noWriteMore
	L"« {} » est imbriqué trop profondément. Choisis un dossier au chemin plus court.", // tooDeep
	L"« {} » se trouve sur un lecteur qui ne peut pas accueillir Logic. Choisis un lecteur interne au format NTFS.", // noLinks
	L"Lecture impossible", // noRead
	L"« {} » est inaccessible ou endommagé. Vérifie le disque ou copie de nouveau le fichier.", // noReadMore
	L"Supprimer Logic Pro ?", // remove
	L"Le programme, les raccourcis, les réglages et les sons téléchargés seront supprimés. Tes projets restent dans le dossier Musique.", // removeMore
	L"Supprimer", // removeYes
	L"Logic Pro a été supprimé", // removed
	L"Tes projets sont toujours dans le dossier Musique.", // removedMore
	L"Conserver les sons et les réglages", // keep
	L"Suppression de Logic Pro", // removing
	L"Tes projets ne sont pas touchés", // removingMore
	L"Tout est déjà inclus. Un clic suffit.", // carried
};
inline const Words kWords_it = {
	L"Trascina qui il tuo Logic Pro", // drop
	L"Lascia, al resto penso io", // over
	L"Un DMG, l’app o una cartella che contiene Logic. Rilascialo ovunque in questa finestra.", // dropText
	L"Scegli file", // pickFile
	L"Scegli cartella", // pickFolder
	L"Do un’occhiata …", // look
	L"Riprova", // again
	L"Logic Pro {} trovato", // found
	L"In “{}”. La versione è adatta. Il tuo file resta com’è.", // foundText
	L"Installa", // install
	L"Lingua", // language
	L"Posizione", // place
	L"Cambia", // change
	L"Spazio necessario", // space
	L"Icona sul desktop", // desktop
	L"Apri i progetti con doppio clic", // projects
	L"Copia di Logic Pro in corso", // copy
	L"Da “{}”", // copyMore
	L"Confronto dei file", // compare
	L"Perché nulla manchi o sia danneggiato", // compareMore
	L"Preparazione per Windows", // windows
	L"Suono, grafica e plug-in", // windowsMore
	L"Ultimi ritocchi", // last
	L"Menu Start e file di progetto", // lastMore
	L"Annulla", // cancel
	L"Logic Pro è pronto", // done
	L"Lo trovi nel menu Start e sul desktop. L’installer non serve più.", // doneDesktop
	L"Lo trovi nel menu Start. L’installer non serve più.", // doneMenu
	L"Apri Logic Pro", // open
	L"Qui non c’è Logic Pro", // notLogic
	L"“{}” non contiene l’app Logic. Sul Mac è nella cartella Applicazioni.", // notLogicMore
	L"Questa copia non è completa", // damaged
	L"Almeno un file manca o è danneggiato. Copia di nuovo Logic Pro dal Mac e riprova.", // damagedMore
	L"La versione {} non è adatta", // version
	L"È supportato Logic Pro 13.0. Trovi questa versione nell’App Store del Mac.", // versionMore
	L"Qui manca spazio", // full
	L"Logic Pro richiede {} GB. Libera spazio o scegli un’altra posizione.", // fullMore
	L"Logic Pro è ancora aperto", // inUse
	L"Salva il progetto ed esci da Logic Pro. Poi puoi continuare qui.", // inUseMore
	L"Qui non posso scrivere", // noWrite
	L"Non è possibile scrivere in “{}”. Scegli un’altra posizione.", // noWriteMore
	L"“{}” ha un percorso troppo lungo. Scegli una cartella con un percorso più breve.", // tooDeep
	L"“{}” si trova su un’unità che non può contenere Logic. Scegli un’unità interna con file system NTFS.", // noLinks
	L"Lettura non riuscita", // noRead
	L"“{}” non è raggiungibile o è danneggiato. Controlla l’unità o copia di nuovo il file.", // noReadMore
	L"Rimuovere Logic Pro?", // remove
	L"Programma, collegamenti, impostazioni e suoni scaricati verranno eliminati. I tuoi progetti restano nella cartella Musica.", // removeMore
	L"Rimuovi", // removeYes
	L"Logic Pro è stato rimosso", // removed
	L"I tuoi progetti sono ancora nella cartella Musica.", // removedMore
	L"Conserva suoni e impostazioni", // keep
	L"Rimozione di Logic Pro", // removing
	L"I tuoi progetti non vengono toccati", // removingMore
	L"È già tutto incluso. Basta un clic.", // carried
};
inline const Words kWords_ja = {
	L"Logic Proをここにドロップ", // drop
	L"離せば、あとはおまかせ", // over
	L"DMG、アプリ、またはLogicの入ったフォルダを、このウインドウのどこにでもドロップしてください。", // dropText
	L"ファイルを選択", // pickFile
	L"フォルダを選択", // pickFolder
	L"中身を確認しています…", // look
	L"もう一度試す", // again
	L"Logic Pro {}が見つかりました", // found
	L"場所：「{}」。対応しているバージョンです。元のファイルは変更されません。", // foundText
	L"インストール", // install
	L"言語", // language
	L"保存場所", // place
	L"変更", // change
	L"必要な容量", // space
	L"デスクトップにアイコンを作成", // desktop
	L"プロジェクトをダブルクリックで開く", // projects
	L"Logic Proをコピーしています", // copy
	L"コピー元：「{}」", // copyMore
	L"ファイルを照合しています", // compare
	L"不足や破損がないことを確認します", // compareMore
	L"Windows用に準備しています", // windows
	L"サウンド、グラフィック、プラグイン", // windowsMore
	L"仕上げをしています", // last
	L"スタートメニューとプロジェクトファイル", // lastMore
	L"キャンセル", // cancel
	L"Logic Proの準備ができました", // done
	L"スタートメニューとデスクトップから開けます。インストーラはもう必要ありません。", // doneDesktop
	L"スタートメニューから開けます。インストーラはもう必要ありません。", // doneMenu
	L"Logic Proを開く", // open
	L"Logic Proが見つかりません", // notLogic
	L"「{}」にLogicのアプリはありません。Macでは「アプリケーション」フォルダにあります。", // notLogicMore
	L"このコピーは不完全です", // damaged
	L"不足または破損しているファイルがあります。MacからLogic Proをもう一度コピーして、やり直してください。", // damagedMore
	L"バージョン{}には対応していません", // version
	L"対応しているのはLogic Pro 13.0です。MacのApp Storeで入手できます。", // versionMore
	L"空き容量が足りません", // full
	L"Logic Proには{} GBが必要です。空き容量を増やすか、別の保存場所を選んでください。", // fullMore
	L"Logic Proが開いています", // inUse
	L"プロジェクトを保存してLogic Proを終了すると、ここから続けられます。", // inUseMore
	L"ここには書き込めません", // noWrite
	L"「{}」に書き込めません。別の保存場所を選んでください。", // noWriteMore
	L"「{}」はパスが長すぎます。より短いパスのフォルダを選んでください。", // tooDeep
	L"「{}」のドライブにはLogicをインストールできません。NTFSでフォーマットされた内蔵ドライブを選んでください。", // noLinks
	L"読み込めません", // noRead
	L"「{}」にアクセスできないか、破損しています。ドライブを確認するか、ファイルをもう一度コピーしてください。", // noReadMore
	L"Logic Proを削除しますか？", // remove
	L"プログラム、ショートカット、設定、ダウンロードしたサウンドが削除されます。プロジェクトは「ミュージック」フォルダに残ります。", // removeMore
	L"削除", // removeYes
	L"Logic Proを削除しました", // removed
	L"プロジェクトは「ミュージック」フォルダに残っています。", // removedMore
	L"サウンドと設定を残す", // keep
	L"Logic Proを削除しています", // removing
	L"プロジェクトには触れません", // removingMore
	L"必要なものはすべて含まれています。クリックするだけで完了です。", // carried
};
inline const Words kWords_ko = {
	L"Logic Pro를 여기로 드래그하세요", // drop
	L"놓으면 나머지는 알아서 할게요", // over
	L"DMG, 앱 또는 Logic이 들어 있는 폴더를 이 창의 아무 곳에나 놓으세요.", // dropText
	L"파일 선택", // pickFile
	L"폴더 선택", // pickFolder
	L"내용을 확인하는 중…", // look
	L"다시 시도", // again
	L"Logic Pro {} 찾음", // found
	L"위치: ‘{}’. 지원되는 버전입니다. 원본 파일은 그대로 유지됩니다.", // foundText
	L"설치", // install
	L"언어", // language
	L"저장 위치", // place
	L"변경", // change
	L"필요한 공간", // space
	L"바탕 화면에 아이콘 만들기", // desktop
	L"더블 클릭으로 프로젝트 열기", // projects
	L"Logic Pro 복사 중", // copy
	L"원본: ‘{}’", // copyMore
	L"파일 비교 중", // compare
	L"빠지거나 손상된 파일이 없는지 확인합니다", // compareMore
	L"Windows에 맞게 설정 중", // windows
	L"사운드, 그래픽, 플러그인", // windowsMore
	L"마무리하는 중", // last
	L"시작 메뉴와 프로젝트 파일", // lastMore
	L"취소", // cancel
	L"Logic Pro를 사용할 수 있습니다", // done
	L"시작 메뉴와 바탕 화면에서 열 수 있습니다. 설치 프로그램은 더 이상 필요하지 않습니다.", // doneDesktop
	L"시작 메뉴에서 열 수 있습니다. 설치 프로그램은 더 이상 필요하지 않습니다.", // doneMenu
	L"Logic Pro 열기", // open
	L"Logic Pro가 없습니다", // notLogic
	L"‘{}’에 Logic 앱이 없습니다. Mac에서는 ‘응용 프로그램’ 폴더에 있습니다.", // notLogicMore
	L"이 사본은 완전하지 않습니다", // damaged
	L"빠지거나 손상된 파일이 있습니다. Mac에서 Logic Pro를 다시 복사한 후 시도하세요.", // damagedMore
	L"버전 {}은(는) 지원되지 않습니다", // version
	L"Logic Pro 13.0을 지원합니다. Mac의 App Store에서 받을 수 있습니다.", // versionMore
	L"공간이 부족합니다", // full
	L"Logic Pro에는 {} GB가 필요합니다. 공간을 확보하거나 다른 위치를 선택하세요.", // fullMore
	L"Logic Pro가 아직 열려 있습니다", // inUse
	L"프로젝트를 저장하고 Logic Pro를 종료하면 여기서 계속할 수 있습니다.", // inUseMore
	L"여기에 쓸 수 없습니다", // noWrite
	L"‘{}’에 쓸 수 없습니다. 다른 위치를 선택하세요.", // noWriteMore
	L"‘{}’의 경로가 너무 깁니다. 경로가 더 짧은 폴더를 선택하세요.", // tooDeep
	L"‘{}’이(가) 있는 드라이브에는 Logic을 설치할 수 없습니다. NTFS로 포맷된 내장 드라이브를 선택하세요.", // noLinks
	L"읽을 수 없습니다", // noRead
	L"‘{}’에 접근할 수 없거나 손상되었습니다. 드라이브를 확인하거나 파일을 다시 복사하세요.", // noReadMore
	L"Logic Pro를 제거할까요?", // remove
	L"프로그램, 바로 가기, 설정 및 다운로드한 사운드가 삭제됩니다. 프로젝트는 음악 폴더에 그대로 남습니다.", // removeMore
	L"제거", // removeYes
	L"Logic Pro가 제거되었습니다", // removed
	L"프로젝트는 음악 폴더에 그대로 있습니다.", // removedMore
	L"사운드 및 설정 유지", // keep
	L"Logic Pro 제거 중", // removing
	L"프로젝트는 건드리지 않습니다", // removingMore
	L"필요한 것이 모두 들어 있습니다. 한 번만 클릭하면 됩니다.", // carried
};
inline const Words kWords_pt = {
	L"Arraste seu Logic Pro para cá", // drop
	L"Solte, eu cuido do resto", // over
	L"Um DMG, o app ou uma pasta com o Logic. Solte em qualquer lugar desta janela.", // dropText
	L"Escolher arquivo", // pickFile
	L"Escolher pasta", // pickFolder
	L"Dando uma olhada …", // look
	L"Tentar de novo", // again
	L"Logic Pro {} encontrado", // found
	L"Em “{}”. A versão é compatível. Seu arquivo fica como está.", // foundText
	L"Instalar", // install
	L"Idioma", // language
	L"Local", // place
	L"Alterar", // change
	L"Espaço necessário", // space
	L"Ícone na área de trabalho", // desktop
	L"Abrir projetos com clique duplo", // projects
	L"Copiando o Logic Pro", // copy
	L"De “{}”", // copyMore
	L"Comparando arquivos", // compare
	L"Para que nada falte nem esteja danificado", // compareMore
	L"Preparando tudo para o Windows", // windows
	L"Som, gráficos e plug-ins", // windowsMore
	L"Últimos retoques", // last
	L"Menu Iniciar e arquivos de projeto", // lastMore
	L"Cancelar", // cancel
	L"O Logic Pro está pronto", // done
	L"Você o encontra no menu Iniciar e na área de trabalho. O instalador não é mais necessário.", // doneDesktop
	L"Você o encontra no menu Iniciar. O instalador não é mais necessário.", // doneMenu
	L"Abrir o Logic Pro", // open
	L"Não há Logic Pro aqui", // notLogic
	L"“{}” não contém o app Logic. No Mac, ele fica na pasta Aplicativos.", // notLogicMore
	L"Esta cópia não está completa", // damaged
	L"Falta pelo menos um arquivo ou ele está danificado. Copie o Logic Pro do Mac outra vez e tente de novo.", // damagedMore
	L"A versão {} não é compatível", // version
	L"O Logic Pro 13.0 é compatível. Você encontra essa versão na App Store do Mac.", // versionMore
	L"Falta espaço aqui", // full
	L"O Logic Pro precisa de {} GB. Libere espaço ou escolha outro local.", // fullMore
	L"O Logic Pro ainda está aberto", // inUse
	L"Salve seu projeto e encerre o Logic Pro. Depois você pode continuar aqui.", // inUseMore
	L"Não posso gravar aqui", // noWrite
	L"Não é possível gravar em “{}”. Escolha outro local.", // noWriteMore
	L"“{}” tem um caminho longo demais. Escolha uma pasta com caminho mais curto.", // tooDeep
	L"“{}” está em uma unidade que não pode receber o Logic. Escolha uma unidade interna com o sistema de arquivos NTFS.", // noLinks
	L"Não foi possível ler", // noRead
	L"“{}” não está acessível ou está danificado. Verifique a unidade ou copie o arquivo outra vez.", // noReadMore
	L"Remover o Logic Pro?", // remove
	L"O programa, os atalhos, os ajustes e os sons baixados serão apagados. Seus projetos ficam na pasta Músicas.", // removeMore
	L"Remover", // removeYes
	L"O Logic Pro foi removido", // removed
	L"Seus projetos continuam na pasta Músicas.", // removedMore
	L"Manter sons e ajustes", // keep
	L"Removendo o Logic Pro", // removing
	L"Seus projetos não são alterados", // removingMore
	L"Já está tudo incluído. Basta um clique.", // carried
};
inline const Words kWords_zh_CN = {
	L"将 Logic Pro 拖到这里", // drop
	L"松开即可，其余交给我", // over
	L"DMG、App 或包含 Logic 的文件夹，拖放到此窗口的任意位置即可。", // dropText
	L"选择文件", // pickFile
	L"选择文件夹", // pickFolder
	L"正在查看内容…", // look
	L"重试", // again
	L"已找到 Logic Pro {}", // found
	L"位于“{}”。版本受支持。你的文件保持不变。", // foundText
	L"安装", // install
	L"语言", // language
	L"安装位置", // place
	L"更改", // change
	L"所需空间", // space
	L"在桌面上创建图标", // desktop
	L"双击打开项目", // projects
	L"正在拷贝 Logic Pro", // copy
	L"来自“{}”", // copyMore
	L"正在比较文件", // compare
	L"确保没有文件缺失或损坏", // compareMore
	L"正在为 Windows 进行设置", // windows
	L"声音、图形和插件", // windowsMore
	L"正在完成", // last
	L"“开始”菜单和项目文件", // lastMore
	L"取消", // cancel
	L"Logic Pro 已准备就绪", // done
	L"你可以在“开始”菜单和桌面上找到它。不再需要安装程序。", // doneDesktop
	L"你可以在“开始”菜单中找到它。不再需要安装程序。", // doneMenu
	L"打开 Logic Pro", // open
	L"这里没有 Logic Pro", // notLogic
	L"“{}”中没有 Logic App。在 Mac 上，它位于“应用程序”文件夹中。", // notLogicMore
	L"此副本不完整", // damaged
	L"至少有一个文件缺失或损坏。请从 Mac 重新拷贝 Logic Pro，然后重试。", // damagedMore
	L"不支持版本 {}", // version
	L"支持 Logic Pro 13.0。你可以在 Mac 的 App Store 中找到此版本。", // versionMore
	L"空间不足", // full
	L"Logic Pro 需要 {} GB。请腾出空间或选择其他位置。", // fullMore
	L"Logic Pro 仍处于打开状态", // inUse
	L"请存储项目并退出 Logic Pro，然后在此继续。", // inUseMore
	L"无法写入此处", // noWrite
	L"无法写入“{}”。请选择其他位置。", // noWriteMore
	L"“{}”的路径过长。请选择路径较短的文件夹。", // tooDeep
	L"“{}”所在的磁盘无法安装 Logic。请选择使用 NTFS 文件系统的内置磁盘。", // noLinks
	L"无法读取", // noRead
	L"“{}”无法访问或已损坏。请检查驱动器或重新拷贝文件。", // noReadMore
	L"要移除 Logic Pro 吗？", // remove
	L"程序、快捷方式、设置和已下载的声音将被删除。你的项目会保留在“音乐”文件夹中。", // removeMore
	L"移除", // removeYes
	L"已移除 Logic Pro", // removed
	L"你的项目仍在“音乐”文件夹中。", // removedMore
	L"保留声音和设置", // keep
	L"正在移除 Logic Pro", // removing
	L"不会改动你的项目", // removingMore
	L"所需内容已全部包含，点按一下即可。", // carried
};
inline const Words kWords_zh_TW = {
	L"將 Logic Pro 拖到這裡", // drop
	L"放開即可，其餘交給我", // over
	L"DMG、App 或包含 Logic 的資料夾，拖放到此視窗的任何位置即可。", // dropText
	L"選擇檔案", // pickFile
	L"選擇資料夾", // pickFolder
	L"正在查看內容…", // look
	L"再試一次", // again
	L"已找到 Logic Pro {}", // found
	L"位於「{}」。版本受支援。你的檔案會保持不變。", // foundText
	L"安裝", // install
	L"語言", // language
	L"安裝位置", // place
	L"更改", // change
	L"所需空間", // space
	L"在桌面上建立圖像", // desktop
	L"按兩下打開專案", // projects
	L"正在拷貝 Logic Pro", // copy
	L"來自「{}」", // copyMore
	L"正在比較檔案", // compare
	L"確保沒有檔案遺失或損毀", // compareMore
	L"正在為 Windows 進行設定", // windows
	L"聲音、圖形與外掛模組", // windowsMore
	L"即將完成", // last
	L"「開始」功能表與專案檔案", // lastMore
	L"取消", // cancel
	L"Logic Pro 已準備就緒", // done
	L"你可以在「開始」功能表和桌面上找到它。不再需要安裝程式。", // doneDesktop
	L"你可以在「開始」功能表中找到它。不再需要安裝程式。", // doneMenu
	L"打開 Logic Pro", // open
	L"這裡沒有 Logic Pro", // notLogic
	L"「{}」中沒有 Logic App。在 Mac 上，它位於「應用程式」資料夾中。", // notLogicMore
	L"此副本不完整", // damaged
	L"至少有一個檔案遺失或損毀。請從 Mac 重新拷貝 Logic Pro，然後再試一次。", // damagedMore
	L"不支援版本 {}", // version
	L"支援 Logic Pro 13.0。你可以在 Mac 的 App Store 中找到此版本。", // versionMore
	L"空間不足", // full
	L"Logic Pro 需要 {} GB。請釋出空間或選擇其他位置。", // fullMore
	L"Logic Pro 仍在開啟中", // inUse
	L"請儲存專案並結束 Logic Pro，然後在此繼續。", // inUseMore
	L"無法寫入此處", // noWrite
	L"無法寫入「{}」。請選擇其他位置。", // noWriteMore
	L"「{}」的路徑過長。請選擇路徑較短的檔案夾。", // tooDeep
	L"「{}」所在的磁碟無法安裝 Logic。請選擇使用 NTFS 檔案系統的內建磁碟。", // noLinks
	L"無法讀取", // noRead
	L"「{}」無法取用或已損毀。請檢查磁碟機或重新拷貝檔案。", // noReadMore
	L"要移除 Logic Pro 嗎？", // remove
	L"程式、捷徑、設定和已下載的聲音將被刪除。你的專案會保留在「音樂」資料夾中。", // removeMore
	L"移除", // removeYes
	L"已移除 Logic Pro", // removed
	L"你的專案仍在「音樂」資料夾中。", // removedMore
	L"保留聲音和設定", // keep
	L"正在移除 Logic Pro", // removing
	L"不會更動你的專案", // removingMore
	L"所需內容已全部包含，按一下即可。", // carried
};
inline const SetupLanguage kLanguages[10] = {
	{L"de-DE", L"de", L"Deutsch", true, L" %", &kWords_de},
	{L"en-US", L"en", L"English", false, L"%", &kWords_en},
	{L"es-ES", L"es", L"Español", true, L" %", &kWords_es},
	{L"fr-FR", L"fr", L"Français", true, L" %", &kWords_fr},
	{L"it-IT", L"it", L"Italiano", true, L"%", &kWords_it},
	{L"ja-JP", L"ja", L"日本語", false, L"%", &kWords_ja},
	{L"ko-KR", L"ko", L"한국어", false, L"%", &kWords_ko},
	{L"pt-BR", L"pt", L"Português", true, L"%", &kWords_pt},
	{L"zh-CN", L"zh_CN", L"简体中文", false, L"%", &kWords_zh_CN},
	{L"zh-TW", L"zh_TW", L"繁體中文", false, L"%", &kWords_zh_TW},
};
inline std::wstring filled(std::wstring t, const std::wstring& v) { const size_t i = t.find(L"{}"); if (i != std::wstring::npos) t.replace(i, 2, v); return t; }
inline int languageOf(const std::wstring& tag) { // de-AT, zh-Hant-TW, pt-PT
	const std::wstring l = tag.substr(0, tag.find(L'-')); if (l == L"zh") return tag.find(L"Hant") != std::wstring::npos || tag.find(L"TW") != std::wstring::npos || tag.find(L"HK") != std::wstring::npos || tag.find(L"MO") != std::wstring::npos ? 9 : 8;
	for (int i = 0; i < 8; i++) if (l == kLanguages[i].logic) return i; return -1; }
inline int systemLanguage() { // the first one of Windows' display languages that we have, else English
	ULONG n = 0, size = 0; if (GetUserPreferredUILanguages(MUI_LANGUAGE_NAME, &n, nullptr, &size) && size) { std::wstring b(size, 0); if (GetUserPreferredUILanguages(MUI_LANGUAGE_NAME, &n, b.data(), &size)) for (size_t at = 0; at < b.size() && b[at];) { const std::wstring one = b.c_str() + at; if (const int i = languageOf(one); i >= 0) return i; at += one.size() + 1; } }
	return 1; }
