FROM ccr.ccs.tencentyun.com/imyai/imyai-sandbox:v1.0.2

USER root

ARG PIP_INDEX_URL=
ENV PLAYWRIGHT_BROWSERS_PATH=/ms-playwright

RUN if [ -n "${PIP_INDEX_URL}" ]; then \
        pip3 install --no-cache-dir -i "${PIP_INDEX_URL}" playwright; \
    else \
        pip3 install --no-cache-dir playwright; \
    fi

RUN playwright install-deps chromium \
    && rm -rf /var/lib/apt/lists/*

RUN playwright install chromium \
    && chmod -R a+rX /ms-playwright \
    && CHROME_BIN="$(find /ms-playwright -type f -name chrome | head -n 1)" \
    && if [ -n "$CHROME_BIN" ]; then ln -sf "$CHROME_BIN" /usr/local/bin/chromium; fi

COPY config/matplotlibrc /etc/matplotlibrc
COPY --chown=user:user config/matplotlibrc /home/user/.config/matplotlib/matplotlibrc
COPY --chmod=755 scripts/verify-sandbox.py /usr/local/bin/verify-sandbox.py

# 保持 USER root 以运行 /usr/bin/envd（envd 执行命令时内部会降权切换到 user）
