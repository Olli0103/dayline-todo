<!-- keywords: synchronisiert nicht, hängt, aufgabe fehlt, abgelehnte änderung, fehler, erneut versuchen, veraltet, alte daten -->

# Probleme beim Synchronisieren lösen

Wird etwas nicht synchronisiert, zeigt Dayline über deiner Liste eine Meldung. Beginne mit dem Status in den Einstellungen.

## Den Status prüfen

1. Öffne **Einstellungen** › **Synchronisierung**.
2. Sieh dir **Status** und **Letztes Problem** an.
3. Wähle **Jetzt synchronisieren**.

| Status | Was du tun kannst |
| --- | --- |
| **Offline** | Verbinde dich mit dem Internet. Deine Änderungen bleiben erhalten. |
| **Server nicht erreichbar** | Prüfe, ob OpenTodo in deinem Browser lädt. Dayline versucht es weiter. |
| **Wartet auf Anmeldung** | [Melde dich erneut an](fix-sign-in.md). |
| **Nicht synchron** | Wähle **Fehlgeschlagene Änderungen erneut senden**. |

## Die Serverversion ist zu alt

Dayline prüft die OpenTodo-Version erneut, sobald die Verbindung wieder da ist. Meldet der Server eine Version vor 1.6.0, bleiben deine ausstehenden Änderungen auf diesem Gerät. Bitte den Serverbetreiber, OpenTodo zu aktualisieren. Wähle danach **Erneut versuchen** im Hinweis oder **Jetzt synchronisieren** in den Einstellungen.

## Namensänderung nicht synchronisiert

Wenn ein Projekt, ein Abschnitt oder ein Label inzwischen einen verschlüsselten Namen hat, behält Dayline den Namen vom Server. Öffne **Anzeigen…** und wähle **Namen kopieren**. In der entsperrten OpenTodo-Web-App kannst du den Namen einfügen.

## Der Server hat eine Änderung abgelehnt

Das passiert zum Beispiel, wenn sich deine Rolle in einem geteilten Projekt geändert hat. Öffne die Meldung und vergleiche deine Änderung mit der Version des Servers. Kopiere, was du noch brauchst, und wähle dann **Version des Servers behalten …**.

## Auf einem Gerät fehlt eine Aufgabe

- Synchronisiere beide Geräte, zuerst das, auf dem du etwas geändert hast.
- Prüfe, ob beide dasselbe Konto und denselben **Arbeitsbereich** verwenden.
- Sieh in **Erledigt** und im **Papierkorb** nach.

## Änderungen kommen spät an

Bei **Live-Aktualisierungen** sollte **Verbunden** stehen, solange Dayline offen ist. Wenn nicht, fragt Dayline stattdessen alle 30 Sekunden nach. Manche Proxys vor einem Server verhindern Live-Aktualisierungen.

> [!IMPORTANT]
> Lösche die App nicht und melde dich nicht ab, um das Problem zu lösen, solange Änderungen warten. Sie gingen verloren.
