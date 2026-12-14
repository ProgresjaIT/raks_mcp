"""
fb_proxy.py — proxy TCP dla protokołu Firebird (port 3050) do podsłuchania ruchu RAKSSQL.

Po co: RAKSSQL rozmawia z bazą przez Firebird wire protocol na porcie 3050.
Ten skrypt wstawia się między RAKS a serwer bazy, zapisuje cały ruch do plików
i na żywo wyłuskuje czytelne ciągi znaków — w tym login z handshake'u oraz SQL.
Dzięki temu ustalamy, jakiego loginu Firebirda używa RAKS i jakie dokładnie
zapytania wysyła, żeby zbudować własnego klienta bazy (bez klikania w okno).

KG/KG to konto OPERATORA w aplikacji RAKS, nie konto Firebirda. Login do bazy
zobaczysz dopiero tutaj, w pierwszym pakiecie od klienta (op_connect).

--- Jak użyć na komputerze z RAKSSQL (DELL) ---

1. Uruchom proxy (nasłuch lokalnie, forward do prawdziwego serwera bazy):

       python fb_proxy.py --target-host 192.168.80.21

   Domyślnie nasłuchuje na 127.0.0.1:3050 i forwarduje do 192.168.80.21:3050.
   Jeśli port 3050 jest lokalnie zajęty, użyj innego, np. --listen-port 3051.

2. Tymczasowo przestaw w konfiguracji RAKSSQL adres serwera bazy na 127.0.0.1
   (albo 127.0.0.1/3051 jeśli zmieniłeś port). ZAPISZ wcześniej starą wartość.

3. Zaloguj się w RAKS-ie (KG/KG) i wykonaj to, co chcesz zrozumieć: otwórz
   Kartoteki -> Towary, wyszukaj towar po indeksie, podejrzyj dokument itp.

4. Zamknij RAKS i PRZYWRÓĆ w jego konfiguracji oryginalny adres 192.168.80.21.

5. Zatrzymaj proxy (Ctrl+C). Wyniki są w katalogu captures/:
       connNNN-c2s.bin   surowy strumień klient -> serwer (do Wireshark/analizy)
       connNNN-s2c.bin   surowy strumień serwer -> klient
       connNNN.strings.log  wyłuskane czytelne ciągi (login, SQL, nazwy pól)

Analiza "po bożemu": Wireshark ma wbudowany dekoder protokołu "gds_db".
Otwórz nim pliki .bin albo nasłuchuj na żywo — da pełny, nazwany rozkład pakietów.
Ten skrypt to szybka ścieżka, nie pełny dekoder protokołu.

Tylko biblioteka standardowa Pythona. Działa na Windows/Linux/macOS, Python 3.8+.
"""

import argparse
import datetime as _dt
import os
import re
import socket
import sys
import threading

# Słowa kluczowe, po których poznajemy, że czytelny ciąg to prawdopodobnie SQL.
_SQL_RE = re.compile(
    rb"\b(SELECT|INSERT|UPDATE|DELETE|EXECUTE|EXEC|MERGE|CALL|DECLARE|"
    rb"CREATE|DROP|ALTER|GRANT)\b",
    re.IGNORECASE,
)

# Dozwolone znaki "drukowalne" dla wyłuskiwania ciągów: ASCII + tab/nl/cr.
_PRINTABLE = set(range(32, 127)) | {9, 10, 13}

_MIN_RUN = 5          # minimalna długość ciągu, żeby go zalogować
_MAX_BUF = 1 << 20    # cap bufora na kierunek (1 MiB), zabezpieczenie pamięci
_print_lock = threading.Lock()


def _ts():
    return _dt.datetime.now().strftime("%H:%M:%S.%f")[:-3]


def _emit(line, logfile):
    """Wypisz na konsolę (z blokadą) i dopisz do pliku logu ciągów."""
    with _print_lock:
        try:
            print(line, flush=True)
        except Exception:
            pass
    try:
        logfile.write(line + "\n")
        logfile.flush()
    except Exception:
        pass


class _StringExtractor:
    """Zbiera bajty jednego kierunku i wyłuskuje kompletne czytelne ciągi.

    Ciąg uznajemy za kompletny, gdy po nim pojawia się bajt nie-drukowalny
    (albo gdy bufor urósł ponad limit). Ogon zostawiamy, bo ciąg może być
    pocięty między segmentami TCP.
    """

    def __init__(self, tag, conn_no, logfile):
        self.tag = tag            # "C->S" lub "S->C"
        self.conn_no = conn_no
        self.logfile = logfile
        self.buf = bytearray()
        self.seen_sql = set()     # dedup SQL na konsoli (plik dostaje wszystko)

    def feed(self, data):
        self.buf.extend(data)
        if len(self.buf) > _MAX_BUF:
            # awaryjne opróżnienie, żeby bufor nie rósł w nieskończoność
            self._scan(flush_all=True)
            del self.buf[:-_MIN_RUN]
            return
        self._scan(flush_all=False)

    def _scan(self, flush_all):
        buf = self.buf
        i = 0
        n = len(buf)
        last_consumed = 0
        while i < n:
            if buf[i] in _PRINTABLE:
                j = i + 1
                while j < n and buf[j] in _PRINTABLE:
                    j += 1
                run_complete = (j < n) or flush_all
                if run_complete and (j - i) >= _MIN_RUN:
                    self._report(bytes(buf[i:j]))
                    last_consumed = j
                    i = j
                    continue
                if not run_complete:
                    # niekompletny ogon — zostaw na później
                    break
                i = j
            else:
                last_consumed = i + 1
                i += 1
        if last_consumed:
            del self.buf[:last_consumed]

    def _report(self, raw):
        try:
            text = raw.decode("latin-1").replace("\r", " ").replace("\n", " ")
        except Exception:
            return
        text = text.strip()
        if len(text) < _MIN_RUN:
            return
        if _SQL_RE.search(raw):
            _emit(f"[{_ts()}] conn{self.conn_no:03d} {self.tag} SQL?  {text}",
                  self.logfile)
        else:
            # zwykłe ciągi (login, host, nazwy pól) — tylko do pliku,
            # żeby nie zalewać konsoli
            try:
                self.logfile.write(
                    f"[{_ts()}] conn{self.conn_no:03d} {self.tag} str   {text}\n")
                self.logfile.flush()
            except Exception:
                pass


def _pump(src, dst, raw_path, extractor, stop):
    """Przekazuj bajty src->dst, zapisując surowo i wyłuskując ciągi."""
    with open(raw_path, "wb") as raw:
        try:
            while not stop.is_set():
                data = src.recv(65536)
                if not data:
                    break
                dst.sendall(data)
                raw.write(data)
                raw.flush()
                extractor.feed(data)
        except OSError:
            pass
        finally:
            stop.set()
            for s in (src, dst):
                try:
                    s.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass


def _handle(client, addr, args, conn_no, log_dir):
    peer = f"{addr[0]}:{addr[1]}"
    with _print_lock:
        print(f"[{_ts()}] conn{conn_no:03d} <- klient {peer}, "
              f"łączę do {args.target_host}:{args.target_port}", flush=True)
    try:
        upstream = socket.create_connection(
            (args.target_host, args.target_port), timeout=10)
    except OSError as e:
        with _print_lock:
            print(f"[{_ts()}] conn{conn_no:03d} BŁĄD połączenia do serwera: {e}",
                  flush=True)
        client.close()
        return

    strings_path = os.path.join(log_dir, f"conn{conn_no:03d}.strings.log")
    logfile = open(strings_path, "a", encoding="utf-8")
    c2s_path = os.path.join(log_dir, f"conn{conn_no:03d}-c2s.bin")
    s2c_path = os.path.join(log_dir, f"conn{conn_no:03d}-s2c.bin")

    stop = threading.Event()
    ex_c2s = _StringExtractor("C->S", conn_no, logfile)
    ex_s2c = _StringExtractor("S->C", conn_no, logfile)

    t1 = threading.Thread(target=_pump,
                          args=(client, upstream, c2s_path, ex_c2s, stop),
                          daemon=True)
    t2 = threading.Thread(target=_pump,
                          args=(upstream, client, s2c_path, ex_s2c, stop),
                          daemon=True)
    t1.start()
    t2.start()
    t1.join()
    t2.join()

    for s in (client, upstream):
        try:
            s.close()
        except OSError:
            pass
    logfile.close()
    with _print_lock:
        print(f"[{_ts()}] conn{conn_no:03d} zamknięte "
              f"(logi: {os.path.basename(strings_path)})", flush=True)


def main(argv=None):
    p = argparse.ArgumentParser(
        description="Proxy TCP dla Firebird (3050) do podsłuchania ruchu RAKSSQL.")
    p.add_argument("--listen-host", default="127.0.0.1",
                   help="adres nasłuchu (domyślnie 127.0.0.1)")
    p.add_argument("--listen-port", type=int, default=3050,
                   help="port nasłuchu (domyślnie 3050)")
    p.add_argument("--target-host", default="192.168.80.21",
                   help="adres serwera Firebird (domyślnie 192.168.80.21)")
    p.add_argument("--target-port", type=int, default=3050,
                   help="port serwera Firebird (domyślnie 3050)")
    p.add_argument("--log-dir", default="captures",
                   help="katalog na logi (domyślnie ./captures)")
    args = p.parse_args(argv)

    log_dir = os.path.abspath(args.log_dir)
    os.makedirs(log_dir, exist_ok=True)

    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        srv.bind((args.listen_host, args.listen_port))
    except OSError as e:
        print(f"Nie mogę nasłuchiwać na {args.listen_host}:{args.listen_port}: {e}",
              file=sys.stderr)
        print("Jeśli port 3050 jest zajęty, użyj np. --listen-port 3051 i wskaż "
              "ten port w konfiguracji RAKSa.", file=sys.stderr)
        return 2
    srv.listen(16)

    print(f"[{_ts()}] fb_proxy nasłuchuje na {args.listen_host}:{args.listen_port}"
          f" -> {args.target_host}:{args.target_port}")
    print(f"[{_ts()}] logi w: {log_dir}")
    print(f"[{_ts()}] Przestaw w RAKS-ie adres serwera bazy na "
          f"{args.listen_host} i zaloguj się. Ctrl+C kończy.")

    conn_no = 0
    try:
        while True:
            client, addr = srv.accept()
            conn_no += 1
            threading.Thread(target=_handle,
                             args=(client, addr, args, conn_no, log_dir),
                             daemon=True).start()
    except KeyboardInterrupt:
        print(f"\n[{_ts()}] zatrzymano. Logi w: {log_dir}")
    finally:
        srv.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
