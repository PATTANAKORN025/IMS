FROM timescale/timescaledb:2.32.3-pg16 AS base

# The upstream image ships gosu built with an outdated Go stdlib
# (CVE-2025-68121). The entrypoint only uses gosu to drop root privileges
# before exec'ing PostgreSQL, so replace it with Alpine's su-exec.
RUN apk add --no-cache su-exec \
  && rm -f /usr/local/bin/gosu /usr/local/bin/su-exec \
  && ln -s /sbin/su-exec /usr/local/bin/gosu

# Rebuild from the merged filesystem so the vulnerable lower-layer Go binary
# is not retained in the image layers or reported by layer-aware scanners.
FROM scratch
COPY --from=base / /
ENV PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    GOSU_VERSION=1.20 \
    LANG=en_US.utf8 \
    PG_MAJOR=16 \
    PG_VERSION=16.16 \
    PG_SHA256=9d5cd8633043b75740d5d59749c6b7365e6aeb53c47098b1a5e80bb18f87881a \
    PGDATA=/var/lib/postgresql/data
ENTRYPOINT ["docker-entrypoint.sh"]
CMD ["postgres"]
EXPOSE 5432
VOLUME ["/var/lib/postgresql/data"]
STOPSIGNAL SIGINT
