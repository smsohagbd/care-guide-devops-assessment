# syntax=docker/dockerfile:1
# Multi-stage build: stage 1 validates the source, stage 2 is a minimal
# Alpine runtime with no build tools and no pip dependencies.
FROM python:3.13.13-alpine3.23 AS build
WORKDIR /build
COPY app/ ./app/
RUN python -m py_compile app/main.py

FROM python:3.13.13-alpine3.23
ARG APP_VERSION=1.0.0
ARG VCS_REF=unknown
LABEL org.opencontainers.image.title="care-guide-service" \
      org.opencontainers.image.description="Small web service for the Care Guide DevOps assessment" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.revision="${VCS_REF}" \
      org.opencontainers.image.source="https://github.com/smsohagbd"
RUN addgroup -S appgroup && adduser -S -u 10001 -G appgroup appuser
WORKDIR /app
COPY --from=build --chown=appuser:appgroup /build/app ./app
USER appuser
ENV PORT=8080 \
    APP_NAME=care-guide-service \
    APP_VERSION=${APP_VERSION} \
    ENVIRONMENT=production \
    LOG_LEVEL=info \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
  CMD python -c "import os,urllib.request; urllib.request.urlopen('http://localhost:'+os.environ.get('PORT','8080')+'/health')"
CMD ["python", "app/main.py"]
