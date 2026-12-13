# RengerNFCpatrol 2.0

Osobny projekt Android (Flutter) dla systemu patroli ochrony.

## Funkcje
- Patrole NFC i punkty kontrolne
- Zdjęcia pojazdów i odczyt tablic (ML Kit)
- Zgłoszenia zdarzeń
- Raporty i historia patroli
- Konfiguracja poczty i administratora
- Tryb ekranu głównego (launcher): po instalacji RengerNFCpatrol może być ekranem startowym telefonu
- Pasek telefonu na dole: Telefon, Wiadomości (SMS), Aparat, Ustawienia oraz stan internetu (Wi-Fi / dane z karty SIM)

## Ustawienie jako ekran główny
Po instalacji naciśnij przycisk Home i wybierz **RengerNFCpatrol → Zawsze**.
Albo: Ustawienia telefonu → Aplikacje → Aplikacje domyślne → Aplikacja ekranu głównego → RengerNFCpatrol.

## Budowanie APK
GitHub Actions → **Build RengerNFCpatrol Android (APK)** → Run workflow.
Po udanym buildzie plik APK będzie dostępny w sekcji Artifacts.

Projekt jest niezależny od repozytorium `android`.
