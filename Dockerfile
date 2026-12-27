FROM python:3.11-slim

WORKDIR /app

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

# Cài đặt dependencies của hệ thống
RUN apt-get update && apt-get install -y --no-install-recommends \
    gcc \
    g++ \
    postgresql-client \
    libpq-dev \
    python3-dev \
    build-essential \
    && rm -rf /var/lib/apt/lists/*

# Copy requirements và cài đặt Python dependencies
COPY requirements.txt .
RUN pip install --upgrade pip wheel "setuptools<81" && \
    pip install --no-cache-dir -r requirements.txt

# Copy toàn bộ project (xem .dockerignore để loại trừ .env, .git, ...)
COPY . .

# Expose port
EXPOSE 8000

# Collect static files, run migrations, then serve with gunicorn.
CMD ["sh", "-c", "python manage.py collectstatic --noinput && python manage.py migrate --noinput && gunicorn Rescue.wsgi:application --bind 0.0.0.0:8000 --workers 2 --threads 2 --timeout 120"]
