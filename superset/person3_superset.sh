#!/usr/bin/env bash
# Install on the course edge node; never run as root.
set -euo pipefail
umask 077
APP="$HOME/superset-hw7"
PORT=18126
mkdir -p "$APP/runtime"
cd "$APP"
if [ -n "$(ss -H -ltn "sport = :$PORT")" ]; then
    echo "Port $PORT already in use; existing instance left untouched." >&2
    exit 1
fi
free -h; df -h "$HOME"
if [ "$(free -m | awk '/^Mem:/{print $7}')" -lt 1024 ]; then
    echo 'At least 1 GiB available memory required for installation.' >&2; exit 1
fi
export PATH="$HOME/.local/bin:$PATH"
if ! command -v uv >/dev/null; then
    curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR="$HOME/.local/bin" UV_NO_MODIFY_PATH=1 sh
fi
if [ ! -x .venv/bin/python ]; then
    uv python install 3.11
    uv venv --seed --python 3.11 .venv
fi
source .venv/bin/activate
python -m pip install 'apache-superset==6.1.0' 'Flask-Caching==2.4.1' rich cachetools psycopg2-binary 'trino[sqlalchemy]' gunicorn
if [ ! -s secret.key ]; then openssl rand -hex 48 > secret.key; fi
chmod 600 secret.key
if [ ! -e superset_config.py ]; then
cat > superset_config.py <<'PY'
from pathlib import Path
BASE = Path(__file__).resolve().parent
SECRET_KEY = (BASE / 'secret.key').read_text().strip()
SQLALCHEMY_DATABASE_URI = f'sqlite:///{BASE}/superset.db'
SQLALCHEMY_TRACK_MODIFICATIONS = False
PY
fi
export SUPERSET_CONFIG_PATH="$PWD/superset_config.py" FLASK_APP=superset
superset db upgrade
superset init
# Create admin only when needed; no password in shell arguments.
if ! python - <<'PY'
from superset.app import create_app
app = create_app()
with app.app_context():
    from superset import security_manager
    raise SystemExit(0 if security_manager.find_user(username='team26') else 1)
PY
then
    echo 'Enter team26 as username in the interactive prompt.'
    superset fab create-admin
fi
gunicorn --daemon --capture-output --bind 127.0.0.1:18126 --workers 1 --threads 2 --timeout 120 --pid runtime/gunicorn.pid --access-logfile runtime/access.log --error-logfile runtime/error.log 'superset.app:create_app()'
for i in $(seq 1 30); do
    if curl -fsS --max-time 3 http://127.0.0.1:18126/health >/dev/null && curl -fsS --max-time 3 http://127.0.0.1:18126/login/ >/dev/null; then echo 'Superset ready'; exit 0; fi
    sleep 2
done
echo 'Startup verification failed; see runtime/error.log' >&2; exit 1
