# Base image of the shop: PHP-FPM 8.4 + WordPress + WooCommerce, same pinned
# versions as production (roles/shop_web/defaults/main.yml). The application
# image built by the CI adds the shop-theme-plugins code on top of it.
FROM php:8.4-fpm-trixie@sha256:09e7d1ca512b427e39e708b56309b288f47fe79fd131b4e889eab88bf5497d10

ARG WP_VERSION=7.1.2
ARG WP_SHA1=761b8101538f0631a0bfc4fba7bc4abeea92f81c
ARG WC_VERSION=11.1.2
ARG WC_SHA256=9de9350a1cf5671b9960afb3151f40f7980e223217a441bf2ea5921b5fce8e9e
ARG IMPORTER_VERSION=0.9.6
ARG IMPORTER_SHA256=85cfad65e24eb3b25ed536f52ce52c3971bd42a852d6f2c6a5bea8c5c429c323
ARG WPCLI_VERSION=2.12.0
ARG WPCLI_SHA512=be928f6b8ca1e8dfb9d2f4b75a13aa4aee0896f8a9a0a1c45cd5d2c98605e6172e6d014dda2e27f88c98befc16c040cbb2bd1bfa121510ea5cdf5f6a30fe8832

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# PHP extensions used by WordPress/WooCommerce; build headers removed afterwards.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      libfcgi-bin libfreetype6 libicu76 libjpeg62-turbo libpng16-16t64 libzip5 mariadb-client rsync unzip \
      libfreetype-dev libicu-dev libjpeg62-turbo-dev libpng-dev libzip-dev \
 && docker-php-ext-configure gd --with-freetype --with-jpeg \
 && docker-php-ext-install -j"$(nproc)" bcmath exif gd intl mysqli opcache zip \
 && apt-get purge -y libfreetype-dev libicu-dev libjpeg62-turbo-dev libpng-dev libzip-dev \
 && apt-get autoremove -y \
 && rm -rf /var/lib/apt/lists/*

# WordPress core and plugins (checksums verified), kept in /usr/src/boutique
# and copied to the shared volume by the entrypoint.
WORKDIR /usr/src/boutique
RUN curl -fsSL -o /tmp/wp.tar.gz "https://wordpress.org/wordpress-${WP_VERSION}.tar.gz" \
 && echo "${WP_SHA1}  /tmp/wp.tar.gz" | sha1sum -c - \
 && tar -xzf /tmp/wp.tar.gz --strip-components=1 \
 && curl -fsSL -o /tmp/wc.zip "https://downloads.wordpress.org/plugin/woocommerce.${WC_VERSION}.zip" \
 && echo "${WC_SHA256}  /tmp/wc.zip" | sha256sum -c - \
 && curl -fsSL -o /tmp/imp.zip "https://downloads.wordpress.org/plugin/wordpress-importer.${IMPORTER_VERSION}.zip" \
 && echo "${IMPORTER_SHA256}  /tmp/imp.zip" | sha256sum -c - \
 && unzip -q /tmp/wc.zip -d wp-content/plugins \
 && unzip -q /tmp/imp.zip -d wp-content/plugins \
 && curl -fsSL -o /usr/local/bin/wp "https://github.com/wp-cli/wp-cli/releases/download/v${WPCLI_VERSION}/wp-cli-${WPCLI_VERSION}.phar" \
 && echo "${WPCLI_SHA512}  /usr/local/bin/wp" | sha512sum -c - \
 && chmod 0755 /usr/local/bin/wp \
 && rm -f /tmp/wp.tar.gz /tmp/wc.zip /tmp/imp.zip

COPY wp-config.php health.php ./
COPY php.ini /usr/local/etc/php/conf.d/90-nexicloud.ini
COPY entrypoint.sh /usr/local/bin/boutique-entrypoint
COPY healthcheck.sh /usr/local/bin/php-fpm-healthcheck

ENTRYPOINT ["/usr/local/bin/boutique-entrypoint"]
CMD ["php-fpm"]
