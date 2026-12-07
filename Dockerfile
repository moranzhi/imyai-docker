# syntax=docker/dockerfile:1.7

ARG ENVD_IMAGE=ccr.ccs.tencentyun.com/ags-image/envd:v0.5.14
FROM ${ENVD_IMAGE} AS envd-source

FROM ubuntu:22.04

ARG TARGETARCH=amd64
ARG APT_MIRROR=mirrors.cloud.tencent.com
ARG PIP_INDEX_URL=https://mirrors.cloud.tencent.com/pypi/simple
ARG NODE_VERSION=20.19.0
ARG NODE_DIST_MIRROR=https://mirrors.cloud.tencent.com/nodejs-release

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    MPLCONFIGDIR=/home/user/.config/matplotlib

# 1. Copy Tencent Cloud AGS envd daemon (must keep 755 executable permissions)
COPY --from=envd-source --chmod=755 /usr/bin/envd /usr/bin/envd

# 2. System tools + Python3 + Office/PDF converters + CJK fonts + WeasyPrint dependencies
RUN if [ -n "${APT_MIRROR}" ]; then \
        sed -i "s|archive.ubuntu.com|${APT_MIRROR}|g; s|security.ubuntu.com|${APT_MIRROR}|g" /etc/apt/sources.list; \
    fi \
    && apt-get update && apt-get install -y --no-install-recommends \
        bash \
        ca-certificates \
        curl \
        git \
        xz-utils \
        zip \
        unzip \
        jq \
        fontconfig \
        python3 \
        python3-pip \
        python3-dev \
        build-essential \
        libreoffice \
        poppler-utils \
        pandoc \
        fonts-noto-cjk \
        fonts-wqy-zenhei \
        fonts-liberation \
        libcairo2 \
        libpango-1.0-0 \
        libpangocairo-1.0-0 \
        libgdk-pixbuf-2.0-0 \
        libffi-dev \
        shared-mime-info \
        libxml2-dev \
        libxslt1-dev \
    && rm -rf /var/lib/apt/lists/*

COPY fonts/99-chinese-font-alias.conf /etc/fonts/conf.d/99-chinese-font-alias.conf
RUN fc-cache -fv

# 3. Install Node.js 20 LTS directly from official/mirror tarball
RUN case "${TARGETARCH}" in \
        amd64) NODE_ARCH="x64" ;; \
        arm64) NODE_ARCH="arm64" ;; \
        *) echo "Unsupported TARGETARCH: ${TARGETARCH}" >&2; exit 1 ;; \
    esac \
    && curl -fsSL "${NODE_DIST_MIRROR}/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-${NODE_ARCH}.tar.xz" -o /tmp/node.tar.xz \
    && tar -xJf /tmp/node.tar.xz -C /usr/local --strip-components=1 \
    && rm -f /tmp/node.tar.xz \
    && node -v \
    && npm -v

# 4. Preinstall Python data analysis, charting, Office, and PDF packages
COPY requirements.txt /tmp/requirements.txt
RUN if [ -n "${PIP_INDEX_URL}" ]; then \
        pip3 install --upgrade pip -i "${PIP_INDEX_URL}" \
        && pip3 install -i "${PIP_INDEX_URL}" -r /tmp/requirements.txt; \
    else \
        pip3 install --upgrade pip \
        && pip3 install -r /tmp/requirements.txt; \
    fi \
    && rm -f /tmp/requirements.txt

# 5. Create default E2B/AGS non-root user (UID 1000) and align /home/user/workspace <-> /workspace
RUN useradd -m -s /bin/bash -u 1000 user \
    && mkdir -p /home/user/workspace /home/user/workspace/output /home/user/.config/matplotlib \
    && chown -R user:user /home/user \
    && ln -s /home/user/workspace /workspace

COPY config/matplotlibrc /etc/matplotlibrc
COPY --chown=user:user config/matplotlibrc /home/user/.config/matplotlib/matplotlibrc
COPY --chmod=755 scripts/verify-sandbox.py /usr/local/bin/verify-sandbox.py

# E2B/AGS envd MUST run as root so it can drop privileges to defaultUsername="user"
# when executing SDK commands and file operations; running envd as USER user causes
# setuid/setgid/setgroups "Operation not permitted" errors.
USER root
WORKDIR /home/user/workspace

# envd listens on management port 49983 (/health, command exec, file ops)
EXPOSE 49983

CMD ["/usr/bin/envd"]
