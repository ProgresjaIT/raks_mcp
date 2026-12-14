# Obraz dla RAKS MCP v2 (raks_db_server.py), budowany przez mcp_loader
# szablonem "dockerfile": mcp_loader bierze ten obraz jako BASE, czyści
# ENTRYPOINT i dokłada most stdio (mcp-proxy). Komendę startową podaje
# run_cmd w zadaniu, np. ["python", "/app/raks_db_server.py"].
FROM python:3.12-slim

# libfbclient2 = natywny klient Firebird (firebird-driver go wymaga do SRP+WireCrypt).
# Firebird 3 client łączy się z serwerem Firebird 4 (Srp256 + WireCrypt Arc4).
# Gdyby auth do FB4 nie przeszło, plan B: podmienić na klienta Firebird 4
# (rozpakować oficjalny tarball i skopiować libfbclient.so.4) — patrz todo.txt.
RUN apt-get update \
    && apt-get install -y --no-install-recommends libfbclient2 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY raks_db_server.py /app/raks_db_server.py

# Zależności globalnie (run_cmd wywołuje /usr/local/bin/python).
RUN pip install --no-cache-dir "mcp==1.30.0" "firebird-driver>=1.10"

# Konfiguracja wchodzi przez env (sekrety z AgentDashboard -> .env kontenera):
#   RAKS_FB_DSN       host:port:ścieżka_bazy osiągalne z kontenera (przez tunel z DELL-a)
#   RAKS_FB_USER      RAKS3000
#   RAKS_FB_PASSWORD  (sekret)
#   RAKS_FB_CHARSET   WIN1250 (domyślne)
#   RAKS_FB_CLIENT    opcjonalnie, gdy libfbclient jest w nietypowej ścieżce
