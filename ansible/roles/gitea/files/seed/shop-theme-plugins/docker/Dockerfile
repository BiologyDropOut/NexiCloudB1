# Application image of the shop: base image (PHP-FPM, WordPress, WooCommerce,
# built on staging-01 from docker/boutique/php in the infrastructure repo)
# plus the code of this repository.
ARG BASE_IMAGE=nexicloud/boutique-base:7.1.2
FROM ${BASE_IMAGE}
COPY plugins/ /usr/src/boutique/wp-content/plugins/
