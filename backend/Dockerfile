# ضرايبي — FastAPI backend image (للـ VPS / Docker)
FROM python:3.11-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1

WORKDIR /app

# psycopg2-binary needs libpq at runtime; curl for healthchecks.
RUN apt-get update && apt-get install -y --no-install-recommends \
        libpq5 curl \
    && rm -rf /var/lib/apt/lists/*

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# application code
COPY app ./app

# optional web bundle (built separately) — mount/copy here if HESABATAK_WEB_DIR set
# COPY static/web ./app/static/web

EXPOSE 8000

# Render/VPS compatible: honour $PORT if provided, default 8000
CMD ["sh", "-c", "uvicorn app.main:app --host 0.0.0.0 --port ${PORT:-8000}"]