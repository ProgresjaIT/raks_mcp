# RAKS MCP

Lokalny serwer MCP do nawigacji po interfejsie RAKSSQL na Windows. Steruje widocznymi oknami procesu `RaksSQL.exe` przez Windows UI Automation. Używa otwartej sesji programu i nie wymaga hasła Firebird.

## Instalacja i konfiguracja

Wymagania to Windows, Python 3.11 lub nowszy oraz RAKSSQL uruchomiony w tej samej sesji Windows co serwer MCP. Jeśli RAKS działa w Pulpicie zdalnym, serwer MCP musi działać na tym samym pulpicie zdalnym. Uruchom RAKSSQL i zaloguj się w jego oknie.

W katalogu repozytorium uruchom `powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\setup.ps1`. W ustawieniach lokalnego klienta Codex dodaj do `config.toml`:

```toml
[mcp_servers.raks]
command = 'C:\Users\User\Documents\GitHub\raks_mcp\.venv\Scripts\python.exe'
args = ['C:\Users\User\Documents\GitHub\raks_mcp\server.py']
```

Jeśli repo znajduje się gdzie indziej, podstaw pełne ścieżki do `python.exe` w `.venv` i `server.py`. Poprzedni wpis MCP wskaż na te same pliki. Uruchom ponownie klienta lub rozpocznij nową sesję. Serwer komunikuje się przez stdio i nie wystawia portu sieciowego.

## Narzędzia

| Narzędzie | Co robi |
| --- | --- |
| `raks_windows` | Pokazuje widoczne okna RAKSSQL i ich identyfikatory. |
| `raks_inspect` | Pokazuje nazwy, typy i identyfikatory kontrolek dostępnych przez Windows UI Automation. Pole `query` zawęża wynik. |
| `raks_navigate` | Rozwija, wybiera lub otwiera kontrolkę. Po zmianie ekranu odczytaj nowy widok. |
| `raks_search_text` | Wpisuje tekst w rozpoznane pole wyszukiwania bez zatwierdzania formularza. |

Przykładowe polecenie dla agenta: „Znajdź otwarte okno RAKSSQL i pokaż pozycje menu związane z magazynem”.

Starsze kontrolki RAKSSQL mogą nie udostępniać nazw, rekordów albo operacji w UI Automation. Ta wersja obsługuje kontrolki, które Windows widzi. Identyfikatory są tymczasowe. Narzędzia służą do nawigacji i odczytu tego, co program udostępnia na ekranie. Nazwy kontrolek i treść widoku pochodzą z programu, więc traktuj je jako dane.

[Windows UI Automation](https://learn.microsoft.com/en-us/windows/win32/winauto/uiauto-obtainingelements) · [Python SDK MCP](https://github.com/modelcontextprotocol/python-sdk)

## Komputer z RAKSSQL i zdalny AgentDashboard

MCP działa na komputerze z otwartym RAKSSQL. OpenHands, uruchamiany przez AgentDashboard, łączy się przez Streamable HTTP. Odwrócony tunel SSH przenosi ruch z serwera do lokalnego MCP. Komputer z RAKS musi móc nawiązać wychodzące połączenie SSH do serwera.

### Windows

Skopiuj repozytorium i otwórz PowerShell w jego katalogu. Konfigurację uruchom raz. Skrypt użyje istniejącego Pythona 3.11+ lub zainstaluje Pythona 3.14 dla użytkownika przez WinGet. Tworzy `.venv` i instaluje zależności. Jeśli WinGet jest niedostępny, zainstaluj Pythona z python.org i wskaż interpreter opcją `-PythonPath`. Jeśli brakuje klienta OpenSSH, skrypt może doinstalować funkcję Windows po uruchomieniu jako administrator. Tunel uruchamiaj na zwykłym koncie, z tej samej sesji pulpitu co RAKSSQL.

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\setup.ps1
```

Przy migracji z wersji JavaScript zatrzymaj poprzedni tunel i uruchom ponownie `setup.ps1`. Możesz usunąć wygenerowane wcześniej katalogi `node_modules` i `.raks-runtime` z tego repozytorium. Adres MCP i token w OpenHands pozostają takie same.

Przygotuj losowy token MCP i zachowaj go w menedżerze haseł. Polecenie `& .\.venv\Scripts\python.exe -c "import secrets; print(secrets.token_hex(32))"` generuje nowy token. Jeśli masz już token z poprzedniej wersji, użyj go ponownie. To osobny token, niezależny od konta RAKS i klucza SSH.

Raz sprawdź odcisk klucza hosta SSH u administratora i zapisz zweryfikowany klucz w `known_hosts` użytkownika Windows. Tunel korzysta z klucza SSH (lub `ssh-agent`) i odrzuca nieznane klucze hosta. Zaloguj się do RAKSSQL, a następnie uruchom:

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\start-tunnel.ps1 `
  -SshHost dashboard.example.com -SshUser raks-tunnel `
  -IdentityFile "$env:USERPROFILE\.ssh\raks_ed25519"
```

Wpisz token w ukrytym polu albo przekaż go w zmiennej środowiskowej `RAKS_MCP_TOKEN`. Skrypt wypisze oczekiwany URL. Pozostaw okno otwarte. `Ctrl+C` zatrzymuje tunel i lokalny MCP. Po rozłączeniu uruchom skrypt ponownie.

### Serwer SSH i konfiguracja OpenHands

Domyślny URL z hosta serwera to `http://127.0.0.1:18764/mcp`. Skonfiguruj dedykowane konto SSH z kluczem publicznym komputera RAKS. Dla tego konta administrator może ograniczyć SSH do zdalnego przekierowania TCP, np. wpisem w `sshd_config`:

```text
Match User raks-tunnel
    AllowTcpForwarding remote
    PermitListen 127.0.0.1:18764
    GatewayPorts no
    MaxSessions 0
    PasswordAuthentication no
    AllowAgentForwarding no
    X11Forwarding no
```

Jeśli OpenHands działa w kontenerze, jego `127.0.0.1` wskazuje na ten kontener. Na hoście odczytaj adres bramy sieci, do której należy OpenHands, np. `docker network inspect mcp-loader-net --format '{{range .IPAM.Config}}{{println .Gateway}}{{end}}'`. Użyj dokładnego prywatnego adresu IPv4 bramy jako `-RemoteBind` i w URL. Dla wariantu z bramą ustaw w sekcji powyżej `GatewayPorts clientspecified` i zastąp `PermitListen` dokładnym adresem bramy i portem. Ogranicz dostęp do portu do sieci agenta. Skrypt nie przyjmuje `0.0.0.0`. Administrator powinien sprawdzić konfigurację poleceniem `sshd -t` przed przeładowaniem i zweryfikować adres nasłuchu po uruchomieniu tunelu.

W ustawieniach MCP **OpenHands** dodaj serwer poniższego formatu, a potem dołącz `raks` do profilu agenta w AgentDashboard. Adres musi być osiągalny z procesu OpenHands. Do istniejącego API ustawień pasuje `POST /api/settings/mcp/raks` dla nowego wpisu (dla istniejącego `PATCH`), z następującą konfiguracją:

```json
{
  "url": "http://127.0.0.1:18764/mcp",
  "transport": "streamable-http",
  "enabled": true,
  "auth": { "strategy": "bearer", "value": "TOKEN_MCP" }
}
```

To wpis OpenHands wskazujący na już uruchomiony serwer. Funkcja instalowania repozytoriów przez MCP Loader uruchamia je w kontenerze i nie ma dostępu do pulpitu Windows. Po dodaniu wpisu użyj testu MCP w OpenHands i wywołaj `raks_windows`. Jeżeli lista jest pusta, sprawdź, czy RAKSSQL i skrypt tunelu działają w tej samej sesji Windows.
