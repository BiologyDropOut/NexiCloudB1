#!/bin/sh
# Copy the code of the image to the volume shared with nginx (read-only
# there), keeping the uploads, then start PHP-FPM.
set -eu
rsync -a --delete --exclude /wp-content/uploads/ /usr/src/boutique/ /var/www/html/
mkdir -p /var/www/html/wp-content/uploads
chown -R www-data:www-data /var/www/html/wp-content/uploads
exec docker-php-entrypoint "$@"
