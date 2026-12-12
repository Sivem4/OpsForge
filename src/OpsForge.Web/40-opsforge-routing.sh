#!/bin/sh
set -eu

case "${OPSFORGE_ROUTING_MODE-compose}" in
    compose) route=compose ;;
    azure)   route=azure ;;
    *) echo 'OPSFORGE_ROUTING_MODE must be compose or azure' >&2; exit 1 ;;
esac

ln -sfn "/etc/nginx/opsforge/routing-$route.conf" /tmp/opsforge-routing.conf
