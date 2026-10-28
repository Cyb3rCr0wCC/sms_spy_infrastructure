FROM postgres:16

# Install necessary dependencies and the official pg_partman package for PostgreSQL 16
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
    postgresql-16-partman && \
    rm -rf /var/lib/apt/lists/*

# Copy your SQL initialization script into the container's entrypoint directory
COPY ./init-scripts/ /docker-entrypoint-initdb.d/