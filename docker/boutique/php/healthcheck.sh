#!/bin/sh
# Container healthcheck: PHP-FPM answers a FastCGI request for health.php.
SCRIPT_NAME=/health.php SCRIPT_FILENAME=/var/www/html/health.php REQUEST_METHOD=GET \
  cgi-fcgi -bind -connect 127.0.0.1:9000 | grep -q ok
