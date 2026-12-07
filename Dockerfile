# Sandbox for tests and (week 2) agent evals: no network at run time, read-only FS, non-root, capped.
FROM python:3.12-slim
COPY --from=ghcr.io/astral-sh/uv:0.9.26 /uv /usr/local/bin/uv
WORKDIR /app
COPY pyproject.toml uv.lock README.md LICENSE ./
COPY src ./src
RUN uv sync --frozen --group dev --no-cache
COPY tests ./tests
COPY fixtures ./fixtures
COPY evals/run_evals.py evals/naive_server.py ./evals/
COPY injection-pack ./injection-pack
COPY action.yml ./
COPY action ./action
COPY .github/workflows ./.github/workflows
ENV PYTHONDONTWRITEBYTECODE=1 UV_NO_SYNC=1 UV_CACHE_DIR=/tmp/uv
USER nobody
CMD ["/app/.venv/bin/pytest", "-q", "-p", "no:cacheprovider"]
