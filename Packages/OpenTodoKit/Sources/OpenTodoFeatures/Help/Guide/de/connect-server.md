<!-- keywords: login, anmelden, api-token, cloudflare, adresse, konto, http, https, service-token, abmelden, oidc, passkey, identitätsanbieter, pocketid, keycloak, authentik -->

# Server verbinden

Du brauchst zwei Dinge: die Adresse, unter der du OpenTodo im Browser öffnest, und ein API-Token aus der OpenTodo-Web-App.

Wenn du Ende-zu-Ende-Verschlüsselung nutzt, lies vor der Anmeldung [Was dein Gerät verlässt](privacy.md). Verwende für verschlüsselte Texte die OpenTodo-Web-App.

## Token erstellen

1. Öffne OpenTodo im Browser.
2. Gehe zu *Einstellungen › Integrationen › API-Tokens*.
3. Erstelle ein Token mit *vollem Zugriff* und kopiere es. Mit einem Token nur zum Lesen lassen sich Änderungen nicht speichern.

## Anmelden

1. Wähle in Dayline **Server verbinden**.
2. Gib die **Serveradresse** ein, zum Beispiel `opentodo.example.com`, und wähle **Weiter**.
3. Füge dein Token unter **API-Token** ein und wähle **Anmelden**.

> [!IMPORTANT]
> Dayline unterstützt `http://` nur im lokalen Netzwerk. Dabei werden dein Token und deine Aufgaben unverschlüsselt übertragen. Verwende möglichst HTTPS. Prüfe bei HTTP vor dem Anmelden die angezeigte Adresse und erlaube die Verbindung nur in einem vertrauenswürdigen Netzwerk. Wenn du zur Eingabe der Adresse zurückgehst, fragt Dayline erneut.

Dayline lädt dann eine Kopie deiner Aufgaben auf dieses Gerät. Wiederhole die Schritte auf jedem iPhone, iPad und Mac. Die Apple Watch nutzt das Konto auf deinem iPhone.

## Wenn Cloudflare Access deinen Server schützt

Dayline erkennt den Schutz und fragt, wie du Zugang bekommst. **Im Browser fortfahren** öffnet die Anmeldung in deinem Browser. Das klappt mit jeder Anmeldeart deines Servers, etwa Google, GitHub, Passkeys oder einem eigenen Identitätsanbieter wie PocketID, Authentik oder Keycloak. **Mit E-Mail-Code anmelden** öffnet die Anmeldung in der App, für eine Einmal-PIN per E-Mail. Hast du ein Service-Token vom Betreiber des Servers, wähle **Service-Token verwenden**. Danach brauchst du trotzdem dein OpenTodo-Token.

## Abmelden

Wähle **Abmelden …** unter **Einstellungen** › **Konto & Server**. Deine Aufgaben bleiben auf dem Server, die Kopie auf diesem Gerät wird gelöscht. Sind noch Änderungen nicht gesendet, warnt dich Dayline vorher.

Die Anmeldung klappt nicht? Siehe [Probleme bei der Anmeldung lösen](fix-sign-in.md).
