FROM python:3.13-alpine AS base

# snmpsim 1.3.x ships modern Python/pysnmp and replaces the EOL Python 3.7 /
# Debian 9 base of tandrup/snmpsim:v0.4 (which carried unfixable OS CVEs).
# cryptography is required by snmpsim's SNMPv3 USM engine at startup.
# Explicit floors keep transitive dependencies off known-vulnerable releases.
RUN pip install --no-cache-dir \
    "snmpsim==1.3.0" \
    cryptography \
    "msgpack>=1.2.3" \
    "setuptools>=78.1.1" \
    "urllib3>=2.8.0" \
    && rm -rf /usr/local/lib/python3.13/site-packages/pip \
        /usr/local/lib/python3.13/site-packages/pip-*.dist-info \
        /usr/local/lib/python3.13/ensurepip \
        /usr/local/bin/pip /usr/local/bin/pip3 /usr/local/bin/pip3.13 \
        /root/.cache

# Flatten to a single rootfs layer so base-image package metadata removed by
# pip upgrades is not reported by layer-based vulnerability scanners.
FROM scratch
COPY --from=base / /
ENV PATH=/usr/local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    LANG=C.UTF-8 \
    PYTHON_VERSION=3.13.18 \
    PYTHON_SHA256=abb0102e6d4ae027509bcb82327d9dd85515b44a3ba8ad538cfc5e9847029f68
WORKDIR /
CMD ["python3"]
