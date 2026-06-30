#syntax=docker/dockerfile:1

# Versions
FROM dunglas/frankenphp:1-php8.5 AS frankenphp_upstream

# The different stages of this Dockerfile are meant to be built into separate images
# https://docs.docker.com/build/building/multi-stage/#stop-at-a-specific-build-stage
# https://docs.docker.com/reference/compose-file/build/#target


# Base FrankenPHP image
FROM frankenphp_upstream AS frankenphp_base

SHELL ["/bin/bash", "-euxo", "pipefail", "-c"]

WORKDIR /app

# persistent deps
# hadolint ignore=DL3008
RUN <<-EOF
	apt-get update
	apt-get install -y --no-install-recommends \
		file \
		default-mysql-client \
		git
    install-php-extensions \
        @composer \
        opcache \
        bcmath \
        exif \
        gd \
        intl \
        mysqli \
        pdo_mysql \
        zip \
        imagick
    rm -rf /var/lib/apt/lists/*
EOF

# Install WP-CLI
RUN <<-EOF
  curl -o /usr/local/bin/wp https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar
  chmod +x /usr/local/bin/wp
EOF

ENV PHP_INI_SCAN_DIR=":$PHP_INI_DIR/app.conf.d"

COPY --link frankenphp/conf.d/20-wp.ini $PHP_INI_DIR/app.conf.d/
COPY --link --chmod=755 frankenphp/docker-entrypoint.sh /usr/local/bin/docker-entrypoint
COPY --link frankenphp/Caddyfile /etc/frankenphp/Caddyfile

ENTRYPOINT ["docker-entrypoint"]

HEALTHCHECK --start-period=60s CMD php -r 'exit(false === @file_get_contents("http://localhost:2019/metrics", context: stream_context_create(["http" => ["timeout" => 5]])) ? 1 : 0);'
CMD [ "frankenphp", "run", "--config", "/etc/frankenphp/Caddyfile" ]

# Dev FrankenPHP image
FROM frankenphp_base AS frankenphp_dev

ENV WP_ENV=development
ENV XDEBUG_MODE=off
ENV FRANKENPHP_WORKER_CONFIG=watch

ARG USER=nonroot

# dev dependencies
RUN <<-EOF
    apt-get update
	install-php-extensions xdebug
    rm -rf /var/lib/apt/lists/*
	mv "$PHP_INI_DIR/php.ini-development" "$PHP_INI_DIR/php.ini"
	git config --system --add safe.directory /app

	# Use "adduser -D ${USER}" for alpine based distros
    useradd -m -s /bin/bash ${USER}
    # Add additional capability to bind to port 80 and 443
    setcap CAP_NET_BIND_SERVICE=+eip /usr/local/bin/frankenphp
    # Give write access to /config/caddy and /data/caddy
    chown -R ${USER}:${USER} /config/caddy /data/caddy /app
EOF

COPY --link frankenphp/conf.d/20-wp.dev.ini $PHP_INI_DIR/app.conf.d/

USER ${USER}

CMD [ "frankenphp", "run", "--config", "/etc/frankenphp/Caddyfile", "--watch" ]

FROM frankenphp_base AS frankenphp_builder

# Copy shared libs of frankenphp and all installed extensions to temporary location
# You can also do this step manually by analyzing ldd output of frankenphp binary and each extension .so file
RUN <<-EOF
	apt-get update
	apt-get install -y --no-install-recommends libtree
	mkdir -p /tmp/libs
	for target in $(which frankenphp) \
		$(find "$(php -r 'echo ini_get("extension_dir");')" -maxdepth 2 -name "*.so"); do
		libtree -pv "$target" 2>/dev/null | grep -oP '(?:── )\K/\S+(?= \[)' | while IFS= read -r lib; do
			[ -f "$lib" ] && cp -n "$lib" /tmp/libs/
		done
	done
EOF

# Distroless Debian base image, make sure this matches the Debian version of the builder
FROM gcr.io/distroless/base-debian13 AS frankenphp_prod
# Docker hardened image alternative
# FROM dhi.io/debian:13

COPY --from=frankenphp_builder /usr/local/bin/frankenphp /usr/local/bin/frankenphp
COPY --from=frankenphp_builder /usr/local/lib/php/extensions /usr/local/lib/php/extensions
COPY --from=frankenphp_builder /tmp/libs /usr/lib

COPY --from=frankenphp_builder /usr/local/etc/php/conf.d /usr/local/etc/php/conf.d
COPY --from=frankenphp_builder /usr/local/etc/php/php.ini-production /usr/local/etc/php/php.ini

# CA certificates for TLS, file/libmagic for Symfony MIME type detection
COPY --from=frankenphp_builder /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --from=frankenphp_builder /etc/ssl/openssl.cnf /etc/ssl/openssl.cnf
COPY --from=frankenphp_builder /usr/bin/file /usr/bin/file
COPY --from=frankenphp_builder /usr/lib/file/magic.mgc /usr/lib/file/magic.mgc

# Config and data dirs must be writable for nonroot, even on a read-only root filesystem
ENV  OPENSSL_CONF=/etc/ssl/openssl.cnf XDG_CONFIG_HOME=/config XDG_DATA_HOME=/data SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
COPY --from=frankenphp_builder --chown=nonroot:nonroot /data /data
COPY --from=frankenphp_builder --chown=nonroot:nonroot /config /config

# Copy your app (kept root-owned) and Caddyfile
COPY . /app
COPY Caddyfile /etc/caddy/Caddyfile

USER nonroot
WORKDIR /app

ENTRYPOINT ["/usr/local/bin/frankenphp", "run", "--config", "/etc/caddy/Caddyfile"]