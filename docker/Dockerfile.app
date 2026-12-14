# ------------------------------------------------------------------
# Stage 1: build LiquidFeedback core, Moonbridge and WebMCP
# ------------------------------------------------------------------
FROM debian:bookworm AS build

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
        build-essential \
        bmake \
        lsb-release \
        ca-certificates \
        lua5.3 \
        liblua5.3-dev \
        libpq-dev \
        postgresql-server-dev-all \
        libbsd-dev \
        libssl-dev \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /build

COPY downloads/moonbridge-v1.1.3.tar.gz downloads/webmcp-v2.2.1.tar.gz /build/
COPY src/liquid_feedback_core-v4.2.2/ /build/liquid_feedback_core/

# LiquidFeedback core (rebuild: the binaries in src/ were built on another host)
RUN cd /build/liquid_feedback_core \
    && make clean && make \
    && mkdir -p /opt/liquid_feedback_core \
    && cp core.sql lf_update lf_update_issue_order lf_update_suggestion_order \
          /opt/liquid_feedback_core/

# Moonbridge
RUN tar -xzf moonbridge-v1.1.3.tar.gz \
    && cd moonbridge-v1.1.3 \
    && bmake MOONBR_LUA_PATH=/opt/moonbridge/?.lua \
    && mkdir -p /opt/moonbridge \
    && cp moonbridge moonbridge_http.lua /opt/moonbridge/

# WebMCP (-L resolves the symlinks into libraries/)
RUN tar -xzf webmcp-v2.2.1.tar.gz \
    && cd webmcp-v2.2.1 \
    && make \
    && mkdir -p /opt/webmcp \
    && cp -RL framework/* /opt/webmcp/

# ------------------------------------------------------------------
# Stage 2: runtime image
# ------------------------------------------------------------------
FROM debian:bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates \
        lua5.3 \
        liblua5.3-0 \
        libpq5 \
        libbsd0 \
        postgresql-client \
        imagemagick \
        sassc \
        curl \
        tini \
    && rm -rf /var/lib/apt/lists/*

COPY --from=build /opt/liquid_feedback_core /opt/liquid_feedback_core
COPY --from=build /opt/moonbridge /opt/moonbridge
COPY --from=build /opt/webmcp /opt/webmcp
COPY src/liquid_feedback_frontend-v4.0.0/ /opt/liquid_feedback_frontend/
COPY docker/entrypoint.sh /usr/local/bin/entrypoint.sh

RUN chmod +x /usr/local/bin/entrypoint.sh \
    && sed -i 's/\r$//' /usr/local/bin/entrypoint.sh \
    && rm -rf /opt/liquid_feedback_frontend/tmp/* \
    && mkdir -p /opt/liquid_feedback_frontend/tmp \
    && chown -R www-data:www-data /opt/liquid_feedback_frontend/tmp

USER www-data
WORKDIR /opt/liquid_feedback_frontend

EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 \
    CMD curl -fsS -o /dev/null http://127.0.0.1:8080/ || exit 1

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/entrypoint.sh"]
